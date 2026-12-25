import 'dart:async';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'speech.dart';

Float32List _samples(Uint8List pcm) {
  final input = ByteData.sublistView(pcm);
  final samples = Float32List(pcm.length ~/ 2);
  for (var i = 0; i < samples.length; i++) {
    samples[i] = input.getInt16(i * 2, Endian.little) / 32768;
  }
  return samples;
}

Future<SpeechGate> openGate(String path) async {
  await sherpa.initBindingsAsync();
  return SileroGate(path);
}

class SileroGate implements SpeechGate {
  SileroGate(String path)
    : _vad = sherpa.VoiceActivityDetector(
        config: sherpa.VadModelConfig(
          debug: false,
          sileroVad: sherpa.SileroVadModelConfig(
            model: path,
            minSpeechDuration: 0.22,
            minSilenceDuration: 1.2,
            maxSpeechDuration: 40,
          ),
        ),
        bufferSizeInSeconds: 65,
      );

  final sherpa.VoiceActivityDetector _vad;
  DateTime? _base;
  int _count = 0;
  int? _detectedAt;
  final _window = Float32List(512);
  int _used = 0;
  String? _place;

  @override
  List<Speech> add(Uint8List pcm, DateTime start, String? place) {
    final result = <Speech>[];
    final data = _samples(pcm);
    var offset = 0;
    while (offset < data.length) {
      final time = start.add(Duration(microseconds: offset * 1000 ~/ 16));
      // Rebase on clock jumps, and bound even uninterrupted speech. Sherpa
      // softens its threshold at maxSpeechDuration, it does not force a cut.
      if (_base != null &&
          (time.difference(_base!).inMilliseconds - _count ~/ 16).abs() >
              1500) {
        result.addAll(finish());
      }
      _base ??= time;
      if (_detectedAt == null) _place = place;
      final n = min(data.length - offset, _window.length - _used);
      _window.setRange(_used, _used + n, data, offset);
      _used += n;
      offset += n;
      _count += n;
      // Sherpa timestamps detections relative to the last accepted window.
      // Feeding whole platform batches clips the onset of short utterances.
      if (_used < _window.length) continue;
      _vad.acceptWaveform(_window);
      _used = 0;
      if (_vad.isDetected()) {
        _detectedAt ??= _count;
      } else {
        _detectedAt = null;
      }
      if (!_vad.isEmpty()) {
        result.addAll(_take());
        // Prefer resetting the sample clock at a natural boundary.
        if (_count >= 30 * 16000) result.addAll(finish());
      }
      // A long silence must not consume the next utterance's time budget.
      // Reserve one second for onset detection and the detector's pre-roll.
      final detected = _detectedAt;
      if (detected == null
          ? _count >= 60 * 16000
          : _count - detected >= 59 * 16000) {
        result.addAll(finish());
      }
    }
    return result;
  }

  List<Speech> _take() {
    final out = <Speech>[];
    while (!_vad.isEmpty()) {
      final segment = _vad.front();
      _vad.pop();
      final n = segment.samples.length ~/ 16 * 16;
      if (n == 0) continue;
      final pcm = Int16List(n);
      for (var i = 0; i < n; i++) {
        pcm[i] = (segment.samples[i] * 32768).round().clamp(-32768, 32767);
      }
      out.add((
        start: _base!.add(Duration(milliseconds: segment.start ~/ 16)),
        pcm: Uint8List.view(pcm.buffer),
        place: _place,
      ));
    }
    return out;
  }

  @override
  List<Speech> finish() {
    if (_base == null) return [];
    if (_used > 0) {
      _window.fillRange(_used, _window.length, 0);
      _vad.acceptWaveform(_window);
      _used = 0;
    }
    _vad.flush();
    final result = _take();
    _vad.reset();
    _count = 0;
    _detectedAt = null;
    _base = null;
    _place = null;
    return result;
  }

  @override
  void close() => _vad.free();
}

// One X-ASR instance per session. A stream per utterance keeps conversations
// independent and avoids loading the diarizer for every short clip.
Future<LocalDecoder> openDecoder(String root) async {
  final events = ReceivePort();
  final replies = StreamIterator<dynamic>(events);
  final isolate = await Isolate.spawn(
    _worker,
    (root, events.sendPort),
    onExit: events.sendPort,
    onError: events.sendPort,
  );
  if (await replies.moveNext() && replies.current is SendPort) {
    return _Decoder(replies.current as SendPort, events, replies);
  }
  events.close();
  isolate.kill();
  throw StateError('无法加载本机转写模型');
}

class _Decoder implements LocalDecoder {
  _Decoder(this.worker, this.events, this.replies);
  final SendPort worker;
  final ReceivePort events;
  final StreamIterator<dynamic> replies;
  @override
  Future<String> decode(Uint8List pcm) async {
    worker.send(TransferableTypedData.fromList([pcm]));
    if (await replies.moveNext() && replies.current is String) {
      return replies.current as String;
    }
    throw StateError('本机转写失败');
  }

  @override
  void close() {
    worker.send(null);
    events.close();
  }
}

Future<void> _worker((String, SendPort) args) async {
  final (root, reply) = args;
  await sherpa.initBindingsAsync();
  final model = sherpa.OfflineRecognizer(
    sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        transducer: sherpa.OfflineTransducerModelConfig(
          encoder: '$root/x-asr-encoder.onnx',
          decoder: '$root/x-asr-decoder.onnx',
          joiner: '$root/x-asr-joiner.onnx',
        ),
        tokens: '$root/x-asr-tokens.txt',
        debug: false,
      ),
    ),
  );
  final requests = ReceivePort();
  reply.send(requests.sendPort);
  try {
    await for (final request in requests) {
      if (request == null) break;
      final samples = _samples(
        (request as TransferableTypedData).materialize().asUint8List(),
      );
      reply.send(_decode(model, samples));
    }
  } finally {
    requests.close();
    model.free();
  }
}

// X-ASR's Zipformer has a finite positional embedding table. Match
// VoxWeave's 15 s core + 1.2 s context per side, even for longer files.
// Prefer a quiet 40 ms boundary in the last two seconds of each core.
int _cut(Float32List samples, int start) {
  const size = 15 * 16000;
  if (start + size >= samples.length) return samples.length;
  var best = double.infinity;
  var cut = start + size;
  for (var i = cut - 640; i >= start + size - 32000; i -= 640) {
    var power = 0.0;
    for (var j = i; j < i + 640; j++) {
      power += samples[j] * samples[j];
    }
    if (power < best) {
      best = power;
      cut = i + 320;
    }
  }
  return cut;
}

String _decode(sherpa.OfflineRecognizer model, Float32List samples) {
  const context = 19200;
  final words = StringBuffer();
  var lastToken = '';
  var start = 0;
  while (start < samples.length) {
    final end = _cut(samples, start);
    final from = max(0, start - context);
    final to = min(samples.length, end + context);
    final stream = model.createStream();
    try {
      stream.acceptWaveform(
        samples: Float32List.sublistView(samples, from, to),
        sampleRate: 16000,
      );
      model.decode(stream);
      final result = model.getResult(stream);
      if (result.tokens.length != result.timestamps.length) {
        throw StateError('离线转写时间戳不完整');
      }
      var first = true;
      for (var i = 0; i < result.tokens.length; i++) {
        final point = from + (result.timestamps[i] * 16000).round();
        if (point < start || point >= end) continue;
        final token = result.tokens[i];
        // Adjacent windows can assign the same punctuation to opposite
        // sides of a quiet boundary. Never collapse repeated spoken words.
        if (!first ||
            token != lastToken ||
            !'。！？.!?，,'.contains(token.trim())) {
          words.write(token);
        }
        lastToken = token;
        first = false;
      }
    } finally {
      stream.free();
    }
    start = end;
  }
  return words
      .toString()
      .replaceAll('▁', ' ')
      .trim()
      .replaceAllMapped(
        RegExp(r'(\p{Script=Han}) (?=\p{Script=Han})', unicode: true),
        (m) => m[1]!,
      )
      .replaceAll(RegExp(r' (?=\p{P})', unicode: true), '');
}
