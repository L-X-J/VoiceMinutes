import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'models.dart';
import 'pipeline.dart';
import 'vault.dart';
import 'voice.dart';

const audio = MethodChannel('vm/audio');
final store = Store();
void toast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> confirm(
  BuildContext c,
  String title,
  String body,
  String ok,
) async =>
    await showDialog<bool>(
      context: c,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(body)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ok),
          ),
        ],
      ),
    ) ??
    false;
String issue(Object e) => e is PlatformException
    ? e.message ?? '操作未完成'
    : e is FileSystemException
    ? '无法保存，请检查剩余空间'
    : e.toString().replaceFirst('Exception: ', '');
String newId() =>
    base64UrlEncode(List.generate(18, (_) => Random.secure().nextInt(256)));

class Store extends ChangeNotifier {
  late Vault db;
  late String root;
  String key = '', workspace = '';
  bool auto = false, notice = false, busy = false;
  ThemeMode theme = ThemeMode.system;
  final meetings = <Meeting>[];
  final profiles = <String, List<List<double>>>{};
  Pipeline? _active;
  bool get running => _active != null;
  Meeting? recording;
  String micState = 'idle', micError = '';
  double level = 0;
  Future<void> _queue = Future.value();
  Future<void> init() async {
    final app = await getApplicationSupportDirectory();
    root = '${app.path}/audio';
    await Directory(root).create(recursive: true);
    db = await Vault.open(app.path);
    final rows = await db.readAll();
    final options = rows.remove('_settings') ?? {};
    theme = ThemeMode.values.byName(options['theme'] ?? 'system');
    workspace = options['workspace'] ?? '';
    auto = options['auto'] == true;
    notice = options['notice'] == true;
    key = await Vault.secure.read(key: 'bailian') ?? '';
    _loadProfiles(rows.remove('_voices') ?? {});
    for (final j in rows.values) {
      final m = Meeting.fromJson(j, root);
      if (m.status == 'processing') {
        m.status = 'failed';
        m.error = '上次处理被中断，可从已保存的步骤继续';
      }
      meetings.add(m);
    }
    meetings.sort((a, b) => b.created.compareTo(a.created));
    if (Platform.isAndroid) {
      await syncMic();
      for (final m in meetings.toList()) {
        if (m.status == 'recording' && m != recording) {
          m.ms =
              await audio
                  .invokeMethod<int>('recover', {'dir': m.dir})
                  .catchError((_) => 0) ??
              0;
          if (m.ms == 0) {
            meetings.remove(m);
          } else {
            m.status = 'local';
          }
        }
      }
    }
    await save();
  }

  void _loadProfiles(Map data) {
    for (final e in data.entries) {
      profiles[e.key] = [
        for (final List v in e.value)
          v.map((i) => (i as num).toDouble()).toList(),
      ];
    }
  }

  Future<void> save() {
    notifyListeners();
    final records = <String, String>{
      '_settings': jsonEncode({
        'theme': theme.name,
        'auto': auto,
        'workspace': workspace,
        'notice': notice,
      }),
      '_voices': jsonEncode(profiles),
      for (final m in meetings) m.id: jsonEncode(m.toJson()),
    };
    final f = _queue.then((_) => db.replace(records));
    _queue = f.catchError((_) {});
    return f;
  }

  Future<void> setKey(String next, String id) async {
    if (next.isEmpty) {
      await Vault.secure.delete(key: 'bailian');
      auto = false;
    } else {
      await Vault.secure.write(key: 'bailian', value: next);
    }
    key = next;
    workspace = id;
    await save();
  }

  Future<void> delete(Meeting m) async {
    if (m == recording || m.status == 'processing') return;
    final dir = Directory(m.dir);
    if (await dir.exists()) await dir.delete(recursive: true);
    meetings.remove(m);
    await save();
  }

  Future<Uint8List> read(Meeting m, int start, int end) async =>
      (await audio.invokeMethod<Uint8List>('read', {
        'dir': m.dir,
        'start': start,
        'end': end,
      }))!;
  Future<void> remember(Meeting m, String speaker, String name) async {
    if (speaker == 'overlap' || name.trim().isEmpty) {
      throw Exception('请选择单人发言并输入姓名');
    }
    final samples =
        m.segments
            .where(
              (s) =>
                  !s.overlap && s.speaker == speaker && s.end - s.start >= 2000,
            )
            .toList()
          ..sort((a, b) => (b.end - b.start).compareTo(a.end - a.start));
    final engine = VoiceEngine();
    final refs = <List<double>>[];
    try {
      for (final s in samples.take(3)) {
        final v = await engine.embed(
          await read(m, s.start, min(s.start + 10000, s.end)),
        );
        if (v.isNotEmpty) refs.add(v);
      }
    } finally {
      await engine.dispose();
    }
    if (refs.isEmpty) throw Exception('需要至少 2 秒清晰的单人语音');
    profiles[name] = [...refs, ...?profiles[name]].take(6).toList();
    m.names[speaker] = name;
    await save();
  }

  Meeting _fresh() {
    final id = newId();
    return Meeting(
      id: id,
      title: '${DateFormat('M月d日 HH:mm').format(DateTime.now())} 会议',
      dir: '$root/$id',
    );
  }

  Future<Meeting?> import({bool shared = false}) async {
    if (busy || recording != null) return null;
    busy = true;
    notifyListeners();
    final m = _fresh();
    try {
      final result = await audio.invokeMapMethod<String, dynamic>(
        shared ? 'importShare' : 'pick',
        {'dir': m.dir},
      );
      if (result == null) return null;
      m.ms = result['ms'];
      m.title = (result['name'] as String).replaceFirst(
        RegExp(r'\.[^.]+$'),
        '',
      );
      meetings.insert(0, m);
      await save();
      return m;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  bool _syncing = false;
  Future<Meeting?> syncMic([Map<String, dynamic>? snapshot]) async {
    if (_syncing && snapshot == null) return null;
    _syncing = true;
    try {
      final data =
          snapshot ?? (await audio.invokeMapMethod<String, dynamic>('status'))!;
      final dir = data['dir'] as String? ?? '';
      if (dir.isEmpty) return null;
      // Android canonicalizes /data/user/0 to /data/data on some devices.
      // The private recording directory's basename is the stable meeting ID.
      final id = dir.split('/').last;
      final m = meetings.where((x) => x.id == id).firstOrNull;
      if (m == null) {
        if (data['state'] == 'idle') await audio.invokeMethod('ack');
        return null;
      }
      micState = data['state'];
      micError = data['error'] ?? '';
      level = (data['level'] as num).toDouble();
      m.ms = data['ms'];
      if (micState == 'idle') {
        recording = null;
        m.status = 'local';
        if (m.ms <= 0) meetings.remove(m);
        await save();
        await audio.invokeMethod('ack');
        return m.ms > 0 ? m : null;
      }
      recording = m;
      notifyListeners();
      return null;
    } finally {
      _syncing = false;
    }
  }

  Future<void> start() async {
    if (busy || recording != null) return;
    busy = true;
    final m = _fresh()..status = 'recording';
    meetings.insert(0, m);
    try {
      await save();
      await audio.invokeMethod('start', {'dir': m.dir});
      await syncMic();
    } catch (_) {
      if (recording == null) {
        meetings.remove(m);
        await save();
      }
      rethrow;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<Meeting?> stop() async {
    if (busy) return null;
    busy = true;
    notifyListeners();
    try {
      final state = await audio.invokeMapMethod<String, dynamic>('stop');
      return await syncMic(state);
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> process(
    BuildContext context,
    Meeting m, {
    bool regenerate = false,
    bool automatic = false,
  }) async {
    if (running || busy) {
      toast(context, '已有任务在执行，请稍后重试');
      return;
    }
    if (key.isEmpty) {
      if (await confirm(
            context,
            '连接阿里云百炼',
            '录音已经保存在设备。配置北京地域 API Key 后即可转写和生成纪要。',
            '去配置',
          ) &&
          context.mounted) {
        await Navigator.of(context).pushNamed('/key');
      }
      if (key.isEmpty || !context.mounted) return;
    }
    if (!automatic &&
        !await confirm(
          context,
          regenerate ? '重新生成纪要？' : '开始云端处理？',
          regenerate
              ? '将根据当前逐字稿重新生成并替换原纪要。费用由你的百炼账户结算。'
              : '语音片段和文字会发给阿里云百炼，按实际用量计费。请确保已获参会人授权。已完成的步骤会保留，超时未确认的请求可能重复计费。',
          '确认处理',
        )) {
      return;
    }
    if (running || busy || !meetings.contains(m)) return;
    if (regenerate) m.checkpoint.clear();
    m.status = 'processing';
    m.error = '';
    m.stage = '准备中';
    m.progress = 0;
    try {
      final p = Pipeline(key: key, workspace: workspace);
      _active = p;
      await save();
      await WakelockPlus.enable().catchError((_) {});
      await p.run(
        m,
        read: (a, b) => read(m, a, b),
        save: save,
        profiles: Map.of(profiles),
      );
      m.status = 'ready';
    } catch (e) {
      m.status = 'failed';
      m.error = issue(e);
    } finally {
      _active = null;
      m.vectors.clear();
      await WakelockPlus.disable().catchError((_) {});
      await save();
    }
  }

  void cancel() => _active?.cancel();
  Future<bool> backup(String password, {required bool restore}) async {
    if (busy || running || recording != null) throw Exception('请先结束当前任务');
    busy = true;
    notifyListeners();
    try {
      if (!restore) {
        final data = jsonEncode({
          'version': 1,
          'meetings': meetings.map((m) => m.toJson()).toList(),
          'profiles': profiles,
        });
        return await audio.invokeMethod<bool>('backup', {
              'password': password,
              'dirs': {for (final m in meetings) m.id: m.dir},
              'metadata': data,
            }) ??
            false;
      }
      final staging = Directory('$root/restore_${newId()}');
      try {
        final raw = await audio.invokeMethod<String>('restore', {
          'password': password,
          'root': staging.path,
        });
        if (raw == null) return false;
        final data = jsonDecode(raw);
        if (data['version'] != 1) throw const FormatException('不支持此备份');
        final imported = <Meeting>[];
        for (final j in data['meetings']) {
          final m = Meeting.fromJson(j, root);
          if (meetings.any((e) => e.id == m.id) ||
              imported.any((e) => e.id == m.id)) {
            continue;
          }
          final folder = Directory('${staging.path}/${m.id}');
          if (!await folder.exists()) throw const FormatException('备份不完整');
          if (!await Directory(m.dir).exists()) {
            await folder.rename(m.dir);
            imported.add(m);
          }
        }
        meetings.addAll(imported);
        meetings.sort((a, b) => b.created.compareTo(a.created));
        _loadProfiles({...data['profiles'], ...profiles});
        await save();
        return true;
      } finally {
        if (await staging.exists()) await staging.delete(recursive: true);
      }
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
