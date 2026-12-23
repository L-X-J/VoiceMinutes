import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../platforms/bridge.dart' show isAndroid, isIOS, storageFailure;
import '../platforms/model_files.dart';
import 'model_manifest.dart';

final offlineModels = OfflineModels();
bool get supportsOfflineModels => isAndroid || isIOS;

enum ModelState {
  inspecting,
  idle,
  waitingWifi,
  waitingNetwork,
  queued,
  downloading,
  retrying,
  switching,
  verifying,
  downloaded,
  extracting,
  checking,
  ready,
  failed,
  cancelled,
}

/// One foreground observer for an OS-owned transfer. Commands and snapshots
/// are serialized, so an old poll cannot undo a cancel or a new start.
class OfflineModels extends ChangeNotifier with WidgetsBindingObserver {
  static const _channel = MethodChannel('vm/offline_models');
  ModelManifest? _manifest;
  String? _root;
  ModelState state = ModelState.inspecting;
  int bytes = 0, retry = 0;
  String file = '', error = '', source = '';
  bool cellular = false, _open = false, _installing = false;
  double? fraction;
  double? speed;
  int generation = 0;
  bool _attached = false, _foreground = true;
  Future<void> _tail = Future.value();
  Timer? _timer;
  final _clock = Stopwatch();
  final _samples = <(int, int)>[];

  int get total => _manifest?.downloadBytes ?? 0;
  int get installed => _manifest?.installedBytes ?? 0;
  bool get ready => state == ModelState.ready;
  bool get canStart => switch (state) {
    ModelState.idle || ModelState.cancelled || ModelState.failed => true,
    _ => false,
  };
  bool get active => !canStart && !ready && state != ModelState.inspecting;
  bool get canCancel =>
      active && !_installing && state != ModelState.downloaded;
  bool get canAllow => canCancel && !cellular && bytes < total;
  bool takeOpenRequest() {
    final open = _open;
    _open = false;
    return open;
  }

  void attach() {
    if (_attached || !supportsOfflineModels) return;
    _attached = true;
    _foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_enqueue('restore'));
  }

  void detach() {
    _attached = false;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _timer?.cancel();
    _samples.clear();
    if (_foreground) {
      if (_installing) {
        unawaited(_checkOpenDuringInstall());
      } else {
        unawaited(_enqueue('snapshot'));
      }
    }
  }

  Future<void> _checkOpenDuringInstall() async {
    // Native still reports "downloaded" while the isolate is running. Only
    // consume the deep link here, without rolling back the install state.
    try {
      await _native('snapshot');
      if (_open) notifyListeners();
    } on PlatformException {
      // Failure to open the sheet must not stop local installation.
    }
  }

  Future<void> start() => _enqueue('start');
  Future<void> allowCellular() => _enqueue('allowCellular');
  Future<void> cancel() => _enqueue('cancel');

  Future<void> _enqueue(String command) => _tail = _tail.then((_) async {
    _timer?.cancel();
    try {
      await _handle(command);
    } catch (e) {
      _fail(storageFailure(e) ? '无法写入模型，请检查本机可用空间后重试' : '无法读取模型任务，请重新准备');
    } finally {
      if (_attached && _foreground && active && !_installing) {
        _timer = Timer(
          const Duration(milliseconds: 500),
          () => unawaited(_enqueue('snapshot')),
        );
      }
    }
  });

  void _fail(String reason) {
    state = ModelState.failed;
    speed = fraction = null;
    error = reason;
    notifyListeners();
  }

  Future<Map<String, dynamic>> _native(String method, [Object? args]) async {
    final value = await _channel.invokeMapMethod<String, dynamic>(method, args);
    if (value == null) throw const FormatException();
    _open |= value['open'] == true;
    return value;
  }

  Future<void> _handle(String command) async {
    if (command == 'start' && !canStart ||
        command == 'cancel' && !canCancel ||
        command == 'allowCellular' && !canAllow) {
      return;
    }
    final manifest = _manifest ??= await ModelManifest.load();
    final root = _root ??= await modelRoot(manifest);
    if (command == 'restore') {
      if (await modelsReady(root, manifest)) {
        state = ModelState.ready;
        notifyListeners();
        await _report('ready', 1);
        await clearModelPackages(root, manifest);
      }
    }
    var snapshot = await _native(switch (command) {
      'cancel' || 'allowCellular' => command,
      _ => 'snapshot',
    });
    if (ready) {
      if (_open) notifyListeners();
      return;
    }
    if (snapshot['version'] != '' &&
        snapshot['version'] != null &&
        snapshot['version'] != manifest.version &&
        snapshot['state'] != 'idle') {
      // The app was upgraded with a different set of models in flight.
      await _native('cancel');
      snapshot = {'state': 'idle', 'freeBytes': snapshot['freeBytes']};
    }
    if (command == 'start') {
      generation++;
      state = ModelState.inspecting;
      error = '';
      notifyListeners();
      // Android counts complete archives and resumable parts together. Other
      // platforms can only guarantee the space held by complete archives.
      final retained = snapshot['version'] == manifest.version
          ? snapshot['retainedBytes'] as int?
          : null;
      final remaining =
          total -
          (retained?.clamp(0, total) ?? retainedModelBytes(root, manifest));
      // Streaming extraction uses no intermediate tar. Keep extra space for
      // filesystem overhead and recordings made while the transfer is active.
      final needed = remaining + installed + 64 * 1024 * 1024;
      final free = snapshot['freeBytes'] as int?;
      if (free != null && free < needed) {
        _fail('可用空间不足，请至少留出 ${(needed / 1e6).ceil()} MB 后重试');
        return;
      }
      snapshot = await _native('start', manifest.request());
    }
    final next = ModelState.values.byName(snapshot['state'] as String);
    // A terminal installation error is local. The native side goes idle.
    if (next == ModelState.idle &&
        state == ModelState.failed &&
        command == 'snapshot') {
      if (_open) notifyListeners();
      return;
    }
    final received = ((snapshot['bytes'] as int?) ?? 0).clamp(0, total);
    final origin = snapshot['source'] as String? ?? '';
    if (state != next || received < bytes || origin != source) _samples.clear();
    state = next;
    bytes = received;
    source = origin;
    file = snapshot['file'] as String? ?? '';
    retry = snapshot['retry'] as int? ?? 0;
    cellular = snapshot['cellular'] == true;
    error = snapshot['error'] as String? ?? '';
    speed = next == ModelState.downloading ? _measure() : null;
    fraction = switch (next) {
      ModelState.waitingWifi ||
      ModelState.waitingNetwork ||
      ModelState.queued => bytes > 0 ? bytes / total : null,
      ModelState.downloading ||
      ModelState.retrying ||
      ModelState.switching => bytes / total,
      _ => null,
    };
    notifyListeners();
    if (next == ModelState.downloaded) await _install(root, manifest);
  }

  double? _measure() {
    _clock.start();
    final now = _clock.elapsedMilliseconds;
    _samples.add((now, bytes));
    _samples.removeWhere((sample) => now - sample.$1 > 4500);
    final (time, start) = _samples.first;
    if (now - time < 1200 || bytes <= start) return null;
    return (bytes - start) * 1000 / (now - time);
  }

  Future<void> _report(String stage, double progress) async {
    try {
      await _channel.invokeMethod<void>('installation', {
        'version': _manifest!.version,
        'state': stage,
        'progress': progress,
      });
    } on PlatformException {
      // Progress notifications are optional. The directory is authoritative.
    } on MissingPluginException {
      // A platform without a live activity can still install verified files.
    }
  }

  Future<void> _install(String root, ModelManifest manifest) async {
    _installing = true;
    final clock = Stopwatch()..start();
    var last = '';
    try {
      await installModels(root, manifest, (progress) {
        if (!_installing) return;
        state = ModelState.values.byName(progress.state);
        file = progress.file;
        fraction = state == ModelState.verifying ? null : progress.fraction;
        if (fraction != null &&
            (last != progress.state || clock.elapsedMilliseconds >= 2000)) {
          unawaited(_report(progress.state, progress.fraction));
          clock.reset();
          last = progress.state;
        }
        notifyListeners();
      });
      await _report('ready', 1);
      await clearModelPackages(root, manifest);
      state = ModelState.ready;
      fraction = 1;
      cellular = false;
      notifyListeners();
    } catch (e) {
      await _report('failed', 0);
      _fail(
        e is FormatException
            ? e.message
            : storageFailure(e)
            ? '安装时空间不足或文件不可写，请释放空间后重试'
            : '模型解压失败，请重试',
      );
    } finally {
      _installing = false;
    }
  }

  void requireRepair() => _fail('本机模型缺失或损坏，请重新下载');
}
