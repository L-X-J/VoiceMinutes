import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ai/model_manifest.dart';
import '../ai/offline_models.dart';
import '../platforms/bridge.dart';
import '../platforms/model_files.dart';
import '../store.dart' show Store, newId;
import 'entry.dart';
import 'inference.dart' if (dart.library.js_interop) 'unsupported.dart';
import 'speech.dart';

Future<SpeechGate> _prepareGate() async {
  final root = await modelRoot(await ModelManifest.load());
  final data = await rootBundle.load('assets/offline_asr/silero_vad.onnx');
  return openGate(await prepareVad(root, Uint8List.sublistView(data)));
}

Future<LocalDecoder> _prepareDecoder() async {
  final manifest = await ModelManifest.load();
  final root = await modelRoot(manifest);
  if (!await modelsReady(root, manifest)) {
    offlineModels.requireRepair();
    throw StateError('离线模型需要重新下载');
  }
  return openDecoder('$root/ready');
}

class Journal extends ChangeNotifier {
  Journal(
    this.library, {
    this.makeGate = _prepareGate,
    this.makeDecoder = _prepareDecoder,
  });
  final Store library;
  final Future<SpeechGate> Function() makeGate;
  final Future<LocalDecoder> Function() makeDecoder;
  final clips = <VoiceClip>[];
  final summaries = <String, String>{};
  final _dirty = <String>{};
  VoiceClip? _writing;
  final _deleting = <String>{};
  SpeechGate? _gate;
  LocalDecoder? _decoder;
  Timer? _poll, _night, _idle;
  Future<void>? _reading;
  int? _epoch;
  bool active = false, paused = false, changing = false, decoding = false;
  bool autoResume = false;
  String get captureLabel => autoResume
      ? '等待自动恢复'
      : paused
      ? '长录音已暂停'
      : '长录音中';
  bool locating = false;
  bool _keepAudio = true;
  bool get keepAudio => _keepAudio;
  String error = '';
  int elapsed = 0;
  String? place;
  bool get occupied => active || changing || decoding;
  String path(VoiceClip clip) => '${library.root}/${clip.id}';
  Iterable<VoiceClip> onDay(String day) => clips.where((c) => c.day == day);

  // Journal rows stay in the encrypted vault and outside all meeting flows,
  // including automatic cloud processing and portable meeting backups.
  Map<String, String> records() => {
    if (_writing case final c?) '_writing_${c.id}': c.encode(),
    if (_deleting.isNotEmpty) '_deleting': jsonEncode(_deleting.toList()),
    for (final c in clips) '_clip_${c.id}': c.encode(),
    if (summaries.isNotEmpty) '_journal': jsonEncode(summaries),
  };

  void restore(Map<String, dynamic> rows) {
    final raw = rows.remove('_journal');
    if (raw is Map) summaries.addAll(raw.cast<String, String>());
    final deleting = rows.remove('_deleting');
    if (deleting is List) {
      _deleting.addAll(deleting.whereType<String>().where(VoiceClip.validId));
    }
    for (final key
        in rows.keys
            .where((k) => k.startsWith('_writing_') && k.length == 33)
            .toList()) {
      _writing = VoiceClip.restore(key.substring(9), rows.remove(key));
    }
    for (final key
        in rows.keys
            .where((k) => k.startsWith('_clip_') && k.length == 30)
            .toList()) {
      final clip = VoiceClip.restore(key.substring(6), rows.remove(key));
      clips.add(clip);
      _dirty.add(clip.day);
    }
    clips.sort((a, b) => a.start.compareTo(b.start));
  }

  // A process death may fall between committing the encrypted file and
  // publishing its row, or between removing a row and unlinking its file.
  Future<void> recover() async {
    final clip = _writing;
    if (clip != null) {
      try {
        final ms = await audio.invokeMethod<int>('recover', {
          'dir': path(clip),
        });
        if (ms == null || ms <= 0) {
          _deleting.add(clip.id);
        } else {
          clips.add(
            VoiceClip(
              clip.id,
              clip.start,
              ms,
              clip.place,
              audioState: clip.audioState,
            ),
          );
          _dirty.add(clip.day);
        }
        if (ms != clip.ms) error = '上次录音中断，最后一段没有完整保存';
      } catch (_) {
        // An unavailable Keychain/Keystore must never trigger a deletion.
        if (await hasClip(path(clip))) {
          clip.failed = true;
          clips.add(clip);
          error = '上次录音中断，请解锁设备后重试最后一段';
        }
      }
      clips.sort((a, b) => a.start.compareTo(b.start));
      _writing = null;
    }
    // A committed transcript with temporary audio is a durable cleanup request.
    // Store.init saves the recovered rows before starting any new transcription.
    for (final clip in clips.where((c) => c.pendingRemoval)) {
      await _discardAudio(clip);
    }
    await _cleanup();
  }

  Future<void> _discardAudio(VoiceClip clip) async {
    try {
      await removeAudio(path(clip));
      clip.audioState = ClipAudio.removed;
    } catch (_) {
      error = '录音未能删除，下次打开时将重试';
    }
  }

  Future<void> _cleanup() async {
    for (final id in _deleting.toList()) {
      try {
        await removeAudio('${library.root}/$id');
        _deleting.remove(id);
      } catch (_) {
        error = '部分文件未能删除，下次打开时将重试';
      }
    }
  }

  void attach() {
    _night ??= Timer.periodic(const Duration(minutes: 1), (_) => maintain());
    offlineModels.addListener(maintain);
    maintain();
  }

  void maintain() {
    if (refresh(DateTime.now())) unawaited(_persist());
    if (!library.busy &&
        library.recording == null &&
        (!library.running || active)) {
      unawaited(_transcribe());
    }
  }

  bool refresh(DateTime now) {
    final today = dayOf(now);
    var changed = false;
    for (final day in _dirty.toList()) {
      if (day.compareTo(today) > 0 ||
          (day == today && now.hour < 21 && !summaries.containsKey(day))) {
        continue;
      }
      _dirty.remove(day);
      final next = summarizeDay(onDay(day));
      if (summaries[day] != next) {
        summaries[day] = next;
        changed = true;
      }
    }
    return changed;
  }

  Future<void> summarize(String day) async {
    summaries[day] = summarizeDay(onDay(day));
    _dirty.remove(day);
    await _persist();
  }

  Future<void> _persist([VoiceClip? clip]) async {
    notifyListeners();
    final discardAfterCommit = clip?.pendingRemoval == true;
    try {
      await library.saveJournal({
        if (clip != null) '_clip_${clip.id}': clip.encode(),
        if (summaries.isNotEmpty) '_journal': jsonEncode(summaries),
      });
      // Never unlink the only copy until the ASR result is committed. A user
      // may delete the whole entry during either await; don't recreate its row.
      if (discardAfterCommit && clip != null && clips.contains(clip)) {
        await _discardAudio(clip);
        if (clip.audioState == ClipAudio.removed && clips.contains(clip)) {
          await library.saveJournal({'_clip_${clip.id}': clip.encode()});
        }
        notifyListeners();
      }
    } catch (_) {
      error = '本机资料保存失败，请检查剩余空间';
      notifyListeners();
    }
  }

  Future<void> start({required bool location, bool keepAudio = true}) async {
    if (active ||
        changing ||
        library.busy ||
        library.recording != null ||
        library.changingEncryption ||
        (library.running && !decoding)) {
      return;
    }
    changing = true;
    error = '';
    notifyListeners();
    try {
      _gate = await makeGate();
      await audio.invokeMethod('start', {
        'dir': '${library.root}/journal_${newId()}',
        'journal': true,
        'encrypted': true,
        'location': location,
      });
      active = true;
      locating = location;
      _keepAudio = keepAudio;
      place = null;
      elapsed = 0;
      paused = false;
      autoResume = false;
      _epoch = null;
      _poll = Timer.periodic(const Duration(milliseconds: 400), (_) => poll());
    } catch (e) {
      _release();
      error = e is PlatformException
          ? e.message ?? '无法启动录音'
          : '无法加载人声检测模型，请检查存储空间';
    } finally {
      changing = false;
      notifyListeners();
    }
  }

  Future<void> poll() async {
    if (!active || changing || _reading != null) return;
    _reading = _drain().catchError((_) => _abort());
    try {
      await _reading;
    } finally {
      _reading = null;
    }
  }

  Future<void> control(String command) async {
    if (!active || changing) return;
    changing = true;
    notifyListeners();
    try {
      await _reading;
      if (!active) return;
      await audio.invokeMethod(command);
      await _drain();
    } catch (_) {
      await _abort();
    } finally {
      changing = false;
      notifyListeners();
    }
  }

  Future<void> _drain() async {
    final data = (await audio.invokeMapMethod<String, dynamic>(
      'journalDrain',
    ))!;
    final gate = _gate!;
    final oldSecond = elapsed ~/ 1000;
    final wasPaused = paused;
    final wasWaiting = autoResume;
    final lastPlace = place;
    final oldError = error;
    elapsed = data['ms'];
    paused = data['state'] == 'paused';
    autoResume = paused && data['autoResume'] == true;
    error = data['error'] ?? '';
    final done = data['state'] == 'idle';
    final speech = <Speech>[];
    for (final chunk in data['chunks'] as List) {
      if (_epoch != chunk['epoch']) speech.addAll(gate.finish());
      _epoch = chunk['epoch'];
      final bytes = chunk['pcm'] as Uint8List;
      if (bytes.isEmpty) continue;
      final lat = chunk['lat'] as double?, lon = chunk['lon'] as double?;
      place = locating && lat != null && lon != null
          ? '${lat.toStringAsFixed(2)}, ${lon.toStringAsFixed(2)}'
          : null;
      speech.addAll(
        gate.add(
          bytes,
          DateTime.fromMillisecondsSinceEpoch(chunk['start']),
          place,
        ),
      );
    }
    if (done || paused) speech.addAll(gate.finish());
    for (final part in speech) {
      await _saveSpeech(part);
    }
    if (done) {
      await audio.invokeMethod('ack');
      _release();
    }
    if (done ||
        speech.isNotEmpty ||
        elapsed ~/ 1000 != oldSecond ||
        paused != wasPaused ||
        autoResume != wasWaiting ||
        lastPlace != place ||
        error != oldError) {
      notifyListeners();
    }
    if (done || speech.isNotEmpty) unawaited(_transcribe());
  }

  Future<void> _saveSpeech(Speech speech) async {
    final clip = VoiceClip(
      newId(),
      speech.start,
      speech.pcm.length ~/ 32,
      speech.place,
      audioState: _keepAudio ? ClipAudio.retained : ClipAudio.temporary,
    );
    final pending = '_writing_${clip.id}';
    _writing = clip;
    try {
      await library.saveJournal({pending: clip.encode()});
      await audio.invokeMethod('journalSave', {
        'dir': path(clip),
        'pcm': speech.pcm,
      });
    } catch (_) {
      await discardPending(path(clip));
      await library.saveJournal({}, [pending]);
      rethrow;
    } finally {
      _writing = null;
    }
    clips.add(clip);
    _dirty.add(clip.day);
    await library.saveJournal({'_clip_${clip.id}': clip.encode()}, [pending]);
  }

  Future<void> _abort() async {
    try {
      await audio.invokeMethod('stop');
      await audio.invokeMethod('ack');
    } catch (_) {
      error = '请通过系统停止录音，或再次点结束';
      notifyListeners();
      return;
    }
    _release();
    error = '录音中断，已保留保存成功的片段，请检查存储空间';
    notifyListeners();
  }

  void _release() {
    _poll?.cancel();
    _gate?.close();
    _gate = null;
    active = false;
    paused = false;
    autoResume = false;
    if (!decoding) _releaseDecoder();
  }

  void _releaseDecoder() {
    _idle?.cancel();
    _decoder?.close();
    _decoder = null;
  }

  Future<void> retry(VoiceClip clip) async {
    if (!clips.contains(clip) || clip.audioState == ClipAudio.removed) return;
    clip.failed = false;
    await _persist(clip);
    maintain();
  }

  Future<void> _transcribe() async {
    if (decoding || !offlineModels.ready) return;
    VoiceClip? pending() =>
        clips.where((c) => c.text == null && !c.failed).firstOrNull;
    if (pending() == null) return;
    _idle?.cancel();
    decoding = true;
    notifyListeners();
    try {
      while (offlineModels.ready) {
        final clip = pending();
        if (clip == null) break;
        try {
          _decoder ??= await makeDecoder();
          if (!clips.contains(clip)) continue;
          final bytes = await audio.invokeMethod<Uint8List>('read', {
            'dir': path(clip),
            'start': 0,
            'end': clip.ms,
          });
          if (bytes == null || bytes.length != clip.ms * 32) {
            throw const FormatException();
          }
          clip.text = await _decoder!.decode(bytes);
        } catch (_) {
          _releaseDecoder();
          clip.failed = true;
        }
        if (!clips.contains(clip)) continue;
        _dirty.add(clip.day);
        refresh(DateTime.now());
        await _persist(clip);
      }
    } finally {
      decoding = false;
      if (!active) {
        _releaseDecoder();
      } else if (_decoder != null) {
        // Keep the model warm during conversation, but release the large
        // native allocations when the phone is quiet for a while.
        _idle = Timer(const Duration(minutes: 3), _releaseDecoder);
      }
      notifyListeners();
    }
  }

  Future<void> delete(List<VoiceClip> removed) async {
    final previous = Map.of(summaries);
    final selected = removed.where(clips.contains).toSet();
    _deleting.addAll(selected.map((c) => c.id));
    clips.removeWhere(selected.contains);
    for (final day in selected.map((c) => c.day).toSet()) {
      if (onDay(day).isEmpty) {
        summaries.remove(day);
        _dirty.remove(day);
      } else if (summaries.containsKey(day)) {
        summaries[day] = summarizeDay(onDay(day));
      }
    }
    try {
      await library.save();
    } catch (_) {
      _deleting.removeAll(selected.map((c) => c.id));
      clips.addAll(selected);
      clips.sort((a, b) => a.start.compareTo(b.start));
      summaries
        ..clear()
        ..addAll(previous);
      rethrow;
    } finally {
      notifyListeners();
    }
    await _cleanup();
    if (_deleting.isEmpty) {
      await library.saveJournal({}, ['_deleting']);
    } else {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    offlineModels.removeListener(maintain);
    _night?.cancel();
    _release();
    super.dispose();
  }
}
