import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Millisecond offsets relative to this window. Empty vectors cannot be enrolled.
/// Speaker embeddings are sensitive, never include them in ASR or LLM requests.
class VoiceSpan {
  const VoiceSpan(
    this.start,
    this.end,
    this.speaker,
    this.vector,
    this.overlap,
  );
  final int start, end;
  final String speaker;
  final List<double> vector;
  final bool overlap;
}

const _samplesPerMs = 16;
const _bytesPerMs = _samplesPerMs * 2;
const _features = 192;
const _modelHashes = {
  'cam.onnx':
      'e6af4d4c444f3dab01d991bb9b7d5af98eb979e329f6c8880a19d5553561ed25',
  'segmentation.onnx':
      '220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079',
};

Future<bool> _valid(String path, String hash) async =>
    await File(path).exists() &&
    (await sha256.bind(File(path).openRead()).first).toString() == hash;

/// sherpa requires filesystem paths. Publish a checked copy using atomic
/// rename, so a cancelled install cannot leave a partial model in use.
Future<String> _install() async {
  final support = await getApplicationSupportDirectory();
  final dir = await Directory('${support.path}/speaker-v1')
      .create(recursive: true);
  for (final entry in _modelHashes.entries) {
    final path = '${dir.path}/${entry.key}';
    if (await Isolate.run(() => _valid(path, entry.value))) continue;
    final data = await rootBundle.load('assets/models/${entry.key}');
    final file = File('$path.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      await file.writeAsBytes(Uint8List.sublistView(data), flush: true);
      if (!await Isolate.run(() => _valid(file.path, entry.value))) {
        throw StateError('声纹模型校验失败，请重新安装应用');
      }
      await file.rename(path);
    } finally {
      if (await file.exists()) await file.delete();
    }
  }
  return dir.path;
}

List<double> _normalized(List<double> v) {
  if (v.length != _features) return const [];
  double square = 0;
  for (final n in v) {
    square += n * n;
  }
  if (square < 1e-10 || !square.isFinite) return const [];
  final norm = sqrt(square);
  return List<double>.generate(v.length, (i) => v[i] / norm, growable: false);
}

double _dot(List<double> a, List<double> b) {
  double score = 0;
  for (int i = 0; i < _features; ++i) {
    score += a[i] * b[i];
  }
  return score;
}

List<double> _centroid(Iterable<List<double>> vs) {
  final sum = List.filled(_features, 0.0);
  for (final v in vs) {
    for (int i = 0; i < _features; ++i) {
      sum[i] += v[i];
    }
  }
  return _normalized(sum);
}

typedef _Candidate = ({double score, String name});

/// Ranks distinct people (not individual samples from the same person).
_Candidate? _choose(
  List<_Candidate> candidates,
  double minimum,
  double margin,
) {
  candidates.sort((a, b) => b.score.compareTo(a.score));
  if (candidates.isEmpty || candidates.first.score < minimum) return null;
  if (candidates.length > 1 &&
      candidates.first.score - candidates[1].score < margin) {
    return null;
  }
  return candidates.first;
}

class VoiceEngine {
  VoiceEngine();
  Future<String>? _dir;
  String? _library;
  bool _closed = false;

  @visibleForTesting
  VoiceEngine.forTest(String path, [this._library]) : _dir = Future.value(path);

  /// Takes mono PCM16LE at 16 kHz. Use the same [centers] only within one
  /// meeting. Native sessions and decoded samples die with the window.
  Future<List<VoiceSpan>> analyze(
    Uint8List pcm,
    Map<String, List<double>> centers,
  ) async {
    if (_closed) throw StateError('语音任务已结束');
    if (pcm.lengthInBytes > 62000 * _bytesPerMs || pcm.lengthInBytes.isOdd) {
      throw ArgumentError('分段需为 16kHz PCM16 单声道，时长不超过 62 秒');
    }
    if (pcm.lengthInBytes < _bytesPerMs) return const [];
    final dir = await (_dir ??= _install());
    final spans = await _run(dir, _library, pcm, false);
    if (_closed) throw StateError('语音任务已结束');
    return reconcile(spans, centers);
  }

  /// For explicitly confirmed clean enrollment clips. Pass 2–10 seconds.
  Future<List<double>> embed(Uint8List pcm) async {
    if (_closed) throw StateError('语音任务已结束');
    if (pcm.lengthInBytes < 2000 * _bytesPerMs || pcm.lengthInBytes.isOdd) {
      return const [];
    }
    final dir = await (_dir ??= _install());
    final sample = Uint8List.sublistView(
      pcm,
      0,
      min(pcm.length, 10000 * _bytesPerMs),
    );
    final spans = await _run(dir, _library, sample, true);
    if (_closed || spans.isEmpty) return const [];
    return spans.single.vector;
  }

  Future<void> dispose() async {
    _closed = true;
    _dir = null;
  }

  /// Heuristics favor a missed match over assigning a stranger's name.
  /// No nearest-neighbor fallback for ambiguous or unregistered speakers.
  static String? match(
    List<double> vector,
    Map<String, List<List<double>>> profiles,
  ) {
    final v = _normalized(vector);
    if (v.isEmpty) return null;
    final scores = <_Candidate>[];
    for (final profile in profiles.entries) {
      if (profile.key.trim().isEmpty) continue;
      final refs = profile.value
          .map(_normalized)
          .where((x) => x.isNotEmpty)
          .toList();
      final center = _centroid(refs);
      if (center.isEmpty) continue;
      final votes = refs.where((r) => _dot(r, v) >= .55).length;
      if (votes < refs.length ~/ 2 + 1) continue;
      scores.add((score: _dot(center, v), name: profile.key));
    }
    return _choose(scores, .68, .12)?.name;
  }

  /// Freeze previous centers while scoring. Within a window two different
  /// clusters must never both inherit the same meeting speaker ID.
  @visibleForTesting
  static List<VoiceSpan> reconcile(
    List<VoiceSpan> local,
    Map<String, List<double>> centers,
  ) {
    final known = {
      for (final e in centers.entries) e.key: _normalized(e.value),
    };
    final vectors = <String, List<double>>{};
    for (final span in local) {
      if (span.overlap) continue;
      if (vectors[span.speaker]?.isNotEmpty ?? false) continue;
      vectors[span.speaker] = _normalized(span.vector);
    }
    final candidates = <String, _Candidate>{};
    for (final local in vectors.entries) {
      if (local.value.isEmpty) continue;
      final candidate = _choose(
        [
          for (final k in known.entries)
            if (k.value.isNotEmpty)
              (score: _dot(local.value, k.value), name: k.key),
        ],
        .56,
        .09,
      );
      if (candidate != null) candidates[local.key] = candidate;
    }
    final assignments = <String, String>{};
    final ranked = candidates.entries.toList()
      ..sort((a, b) => b.value.score.compareTo(a.value.score));
    for (final e in ranked) {
      if (!assignments.containsValue(e.value.name)) {
        assignments[e.key] = e.value.name;
      }
    }
    var next = centers.length + 1;
    for (final local in vectors.entries) {
      final id = assignments[local.key];
      if (id == null) {
        while (centers.containsKey('S$next')) {
          next++;
        }
        final fresh = 'S${next++}';
        assignments[local.key] = fresh;
        centers[fresh] = local.value;
      } else if (candidates[local.key]!.score >= .67) {
        // Keep a conservative running centroid, never update saved profiles.
        centers[id] = _centroid([known[id]!, known[id]!, local.value]);
      }
    }
    return [
      for (final s in local)
        if (s.overlap)
          VoiceSpan(s.start, s.end, 'overlap', const [], true)
        else
          VoiceSpan(s.start, s.end, assignments[s.speaker]!, s.vector, false),
    ];
  }
}

Future<List<VoiceSpan>> _run(
  String dir,
  String? library,
  Uint8List pcm,
  bool enrollment,
) {
  final data = TransferableTypedData.fromList([pcm]);
  return Isolate.run(
    () => _infer(dir, library, data.materialize(), enrollment),
  );
}

typedef VoiceTurn = ({int start, int end, int speaker});

/// Split at every boundary. A shared portion belongs to 'overlap' exactly
/// once and can never enter a speaker's template.
@visibleForTesting
List<VoiceTurn> voiceTimeline(List<VoiceTurn> spans, int durationMs) {
  final cuts = <int>{};
  for (final s in spans) {
    cuts.add(s.start.clamp(0, durationMs));
    cuts.add(s.end.clamp(0, durationMs));
  }
  final sorted = cuts.toList()..sort();
  final result = <VoiceTurn>[];
  for (var i = 1; i < sorted.length; ++i) {
    int start = sorted[i - 1];
    final end = sorted[i];
    final active = {
      for (final s in spans)
        if (s.start < end && s.end > start) s.speaker,
    };
    if (active.isEmpty) continue;
    final speaker = active.length == 1 ? active.single : -1;
    if (result.isNotEmpty &&
        result.last.speaker == speaker &&
        start - result.last.end <= 350) {
      start = result.removeLast().start;
    }
    result.add((start: start, end: end, speaker: speaker));
  }
  return result;
}

List<double> _extract(
  sherpa.SpeakerEmbeddingExtractor ex,
  Float32List samples,
) {
  double square = 0;
  for (final sample in samples) {
    square += sample * sample;
  }
  if (square < samples.length * 1e-7) return const [];
  final stream = ex.createStream();
  try {
    stream.acceptWaveform(samples: samples, sampleRate: 16000);
    stream.inputFinished();
    if (!ex.isReady(stream)) return const [];
    return _normalized(ex.compute(stream));
  } finally {
    stream.free();
  }
}

List<VoiceSpan> _infer(
  String dir,
  String? library,
  ByteBuffer bytes,
  bool enrollment,
) {
  final ms = bytes.lengthInBytes ~/ _bytesPerMs;
  final raw = ByteData.view(bytes);
  final samples = Float32List(_samplesPerMs * ms);
  int peak = 0;
  for (var i = 0; i < samples.length; ++i) {
    final sample = raw.getInt16(2 * i, Endian.little);
    peak = max(peak, sample.abs());
    samples[i] = sample / 32768;
  }
  if (peak < 16) return [];
  if (ms < 1000) return [VoiceSpan(0, ms, '0', const [], false)];
  sherpa.initBindings(library);
  final config = sherpa.SpeakerEmbeddingExtractorConfig(
    model: '$dir/cam.onnx',
    debug: false,
  );
  late List<VoiceTurn> turns;
  if (!enrollment) {
    final sd = sherpa.OfflineSpeakerDiarization(
      sherpa.OfflineSpeakerDiarizationConfig(
        segmentation: sherpa.OfflineSpeakerSegmentationModelConfig(
          pyannote: sherpa.OfflineSpeakerSegmentationPyannoteModelConfig(
            model: '$dir/segmentation.onnx',
          ),
          debug: false,
        ),
        embedding: config,
      ),
    );
    try {
      final output = sd.process(samples: samples);
      turns = voiceTimeline([
        for (final t in output)
          (
            start: (t.start * 1000).round(),
            end: (t.end * 1000).round(),
            speaker: t.speaker,
          ),
      ], ms);
    } finally {
      sd.free();
    }
    if (turns.isEmpty) {
      return ms < 3000 ? [VoiceSpan(0, ms, '0', const [], false)] : [];
    }
  }
  final ex = sherpa.SpeakerEmbeddingExtractor(config: config);
  try {
    if (enrollment) {
      return [VoiceSpan(0, ms, '0', _extract(ex, samples), false)];
    }
    final reps = <int, List<double>>{};
    for (final speaker
        in turns.map((t) => t.speaker).where((i) => i >= 0).toSet()) {
      final clean =
          turns
              .where((t) => t.speaker == speaker && t.end - t.start >= 2000)
              .toList()
            ..sort((a, b) => (b.end - b.start).compareTo(a.end - a.start));
      final vectors = <List<double>>[];
      for (final t in clean.take(3)) {
        final length = min(t.end - t.start, 8000);
        final start = ((t.start + t.end - length) ~/ 2) * _samplesPerMs;
        final clip = Float32List.sublistView(
          samples,
          start,
          start + length * _samplesPerMs,
        );
        final vector = _extract(ex, clip);
        if (vector.isNotEmpty) vectors.add(vector);
      }
      if (vectors.isEmpty) continue;
      final consistent = vectors.where(
        (v) =>
            vectors.where((w) => _dot(v, w) >= .50).length >
            vectors.length ~/ 2,
      );
      reps[speaker] = _centroid(consistent);
    }
    return [
      for (final t in turns)
        VoiceSpan(
          t.start,
          t.end,
          '${t.speaker}',
          reps[t.speaker] ?? const [],
          t.speaker < 0,
        ),
    ];
  } finally {
    ex.free();
  }
}
