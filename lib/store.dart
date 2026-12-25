import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'ai/catalog.dart';
import 'ai/local_minutes.dart';
import 'ai/offline_models.dart';
import 'ai/text_endpoint.dart';
import 'import_progress.dart';
import 'journal/journal.dart';
import 'models.dart';
import 'pipeline.dart';
import 'platforms/bridge.dart';
import 'platforms/demo_library.dart';
import 'platforms/ios_processing.dart';
import 'vault.dart';
import 'usage.dart';

export 'platforms/bridge.dart' show audio;

final store = Store();

/// Kept only by the originating detail page. This grant never authorizes
/// cloud processing, and is consumed before starting any asynchronous work.
class OfflineGrant {
  OfflineGrant(Meeting meeting, this.generation)
    : _meeting = meeting,
      _id = meeting.id,
      _dir = meeting.dir,
      _archived = meeting.archived,
      _ms = meeting.ms;
  final Meeting _meeting;
  final String _id, _dir;
  final bool _archived;
  final int _ms, generation;
  bool _spent = false;

  bool matches(Store library, Meeting meeting) =>
      !_spent &&
      identical(meeting, _meeting) &&
      meeting.id == _id &&
      meeting.dir == _dir &&
      meeting.archived == _archived &&
      meeting.ms == _ms &&
      _ms > 0 &&
      library.meetings.contains(meeting) &&
      !library.busy &&
      !library.running &&
      library.recording == null &&
      !meeting.pendingReview &&
      !meeting.transcriptionComplete &&
      meeting.status != 'recording' &&
      meeting.status != 'processing' &&
      meeting.checkpoint['taskId'] == null;

  bool consume(Store library, Meeting meeting, int currentGeneration) {
    final valid = currentGeneration == generation && matches(library, meeting);
    _spent = true;
    return valid;
  }
}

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
  String ok, {
  Widget? beforeMessage,
}) async =>
    await showDialog<bool>(
      context: c,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: beforeMessage == null
              ? Text(body)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    beforeMessage,
                    const Divider(height: 24),
                    Text(body),
                  ],
                ),
        ),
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

// The in-memory AAC encoder is implemented by the Android audio bridge.
bool get supportsUploadChoice =>
    !isBrowser && defaultTargetPlatform == TargetPlatform.android;

Widget _uploadChoice(
  int ms,
  bool initial,
  String summary,
  ValueChanged<bool> onChanged,
) {
  // Mono PCM16 at 16 kHz is 32 bytes per millisecond. 48 kbps AAC with
  // ADTS framing averages roughly 22 decimal MB per hour, codec-dependent.
  final wav = ((ms * 32 + 44) / 1000000).toStringAsFixed(1);
  final aac = (22 * ms / 3600000).toStringAsFixed(1);
  var compressed = initial;
  return StatefulBuilder(
    builder: (context, setState) => RadioGroup<bool>(
      groupValue: compressed,
      onChanged: (value) {
        if (value == null) return;
        setState(() => compressed = value);
        onChanged(value);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(summary),
          const SizedBox(height: 12),
          Text('本次上传方式', style: Theme.of(context).textTheme.titleSmall),
          RadioListTile<bool>(
            value: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('压缩后上传 AAC'),
            subtitle: Text('约 $aac MB · 需要等待压缩，更省流量'),
          ),
          RadioListTile<bool>(
            value: false,
            contentPadding: EdgeInsets.zero,
            title: const Text('直接上传 WAV'),
            subtitle: Text('约 $wav MB · 省去压缩，慢网下可能更耗时'),
          ),
          Text(
            '仅本次生效，不改变默认方式和本机录音加密设置。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
  );
}

String issue(Object e) => e is PlatformException
    ? e.message ?? '操作未完成'
    : storageFailure(e)
    ? '无法保存，请检查剩余空间'
    : e.toString().replaceFirst('Exception: ', '');
String newId() =>
    base64UrlEncode(List.generate(18, (_) => Random.secure().nextInt(256)));

Future<void> chooseAudioEncryption(BuildContext context, bool enabled) async {
  if (store.changingEncryption || store.encryptAudio == enabled) return;
  if (!enabled &&
      !await confirm(
        context,
        '关闭本机录音加密？',
        isBrowser
            ? '今后的音频将明文保存在该网站的浏览器数据库中。已有会议不受影响。'
            : '今后录音和导入的音频将以明文保存在应用私有目录。能访问该目录的人可以读取音频。已有会议、文字、API Key 和加密备份不受影响。\n\n'
                  '关闭可省去加密耗时。长录音仍需解码、转为单声道并写入本机。你可以随时重新开启。',
        '确认关闭',
      )) {
    return;
  }
  if (!context.mounted) return;
  try {
    await store.setAudioEncryption(enabled);
  } catch (_) {
    if (context.mounted) toast(context, '无法保存录音加密设置，已保留原设置');
  }
}

class Store extends ChangeNotifier {
  late Vault db;
  late final journal = Journal(this)..addListener(_journalChanged);
  var _journalState = (false, false);

  void _journalChanged() {
    final next = (journal.occupied, journal.active);
    if (_journalState == next) return;
    _journalState = next;
    notifyListeners();
  }

  @override
  void dispose() {
    journal.dispose();
    super.dispose();
  }

  late String root;
  String key = '', workspace = '';
  bool auto = false, notice = false, busy = false;
  bool autoUpdateCheck = true;
  bool onboarded = true;
  bool offlineIntroShown = false;
  final _demos = DemoLibrary();
  Set<String> get demoIds => _demos.idsIn(meetings);
  bool get showDemoNotice =>
      isBrowser &&
      onboarded &&
      !_demos.deferred &&
      !_demos.acknowledged &&
      demoIds.isNotEmpty;

  Future<void> keepDemos({bool later = false}) async {
    if (later) {
      _demos.deferred = true;
      notifyListeners();
      return;
    }
    _demos.acknowledged = true;
    try {
      await save();
    } catch (_) {
      _demos.acknowledged = false;
      notifyListeners();
      rethrow;
    }
  }

  List<Meeting> get removableDemos => meetings.where(_demos.canClear).toList();

  Future<void> clearDemos(List<Meeting> confirmed) async {
    if (!isBrowser ||
        busy ||
        running ||
        recording != null ||
        confirmed.isEmpty) {
      throw StateError('请先结束当前任务');
    }
    busy = true;
    final previous = _demos.acknowledged;
    notifyListeners();
    try {
      // Re-verify the confirmed objects and original bytes. Never broaden a
      // selection after confirmation, even if other meetings were restored.
      for (final m in confirmed) {
        if (!_demos.canClear(m) || !await db.matchesDemoAudio(m.id)) {
          throw StateError('会议已改变，无法清除');
        }
      }
      if (confirmed.any((m) => !meetings.contains(m) || !_demos.canClear(m))) {
        throw StateError('会议已改变，无法清除');
      }
      final before = meetings.toList();
      meetings.removeWhere(confirmed.contains);
      _demos.acknowledged = true;
      try {
        // vmDB.replace removes all matching audio ranges and metadata,
        // including demo provenance, in a single revision-checked transaction.
        await save();
      } catch (_) {
        meetings
          ..clear()
          ..addAll(before);
        _demos.acknowledged = previous;
        rethrow;
      }
      for (final m in confirmed) {
        _demos.forget(m);
      }
      // Cancel any pending decoder and reap late PCM writes. Derive paths
      // only from the verified IDs, never from a mutable directory field.
      await Future.wait(confirmed.map((m) => removeAudio('$root/${m.id}')));
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  bool promptHintShown = false;
  void Function(Meeting, List<UsageRecord>, bool, bool)? onCompleted;

  // Each actual request has its own ID. Save independently of document
  // application so cancelling, undoing or rejecting a draft keeps its usage.
  UsageSession usageSession(
    Meeting meeting, {
    bool revision = false,
    void Function(UsageRecord)? onRecord,
  }) => UsageSession(
    meetingId: meeting.id,
    mode: 'markdown',
    revision: revision,
    onRecord: (record) async {
      if (!UsageRecord.upsert(meeting.usage, record)) return;
      onRecord?.call(record);
      if (!meetings.contains(meeting)) return;
      try {
        await save();
      } catch (_) {
        // Keep it in memory for the next checkpoint. Never repeat a paid
        // request because a metering write was interrupted.
        usageWriteFailed = true;
        notifyListeners();
      }
    },
  );
  bool usageWriteFailed = false;

  bool shouldShowPromptHint(Meeting meeting) =>
      !promptHintShown &&
      !demoIds.contains(meeting.id) &&
      meeting.status == 'ready' &&
      meeting.markdown.trim().isNotEmpty;

  String markdownPrompt = defaultMarkdownPrompt;
  bool _minuteSettingsConfigured = false;
  Map<String, Object> get _minuteSettings => {
    // Keep the old preference as a record of consent to automatic
    // processing with the prompt and speaker names.
    'defaultMinuteMode': 'markdown',
    'markdownPrompt': markdownPrompt,
    'minuteSettingsConfigured': _minuteSettingsConfigured,
  };

  void _loadMinuteSettings(Map options) {
    final prompt = options['markdownPrompt'];
    markdownPrompt = prompt is String && prompt.trim().isNotEmpty
        ? prompt
        : defaultMarkdownPrompt;
    _minuteSettingsConfigured =
        options['minuteSettingsConfigured'] == true ||
        markdownPrompt != defaultMarkdownPrompt;
  }

  Future<void> setMinuteSettings(String prompt) async {
    if (prompt.trim().isEmpty) throw const FormatException('系统提示词不能为空');
    if (busy || _savingPreferences) throw StateError('请等待保存完成');
    final previous = _minuteSettings;
    _savingPreferences = true;
    markdownPrompt = prompt;
    _minuteSettingsConfigured = true;
    try {
      await save();
    } catch (_) {
      _loadMinuteSettings(previous);
      rethrow;
    } finally {
      _savingPreferences = false;
      notifyListeners();
    }
  }

  bool _savingPreferences = false;

  // Only the active, uncommitted text stream. Never saved or backed up.
  final _markdownStream = StringBuffer();
  String get markdownDraft => _markdownStream.toString();
  TextEndpoint? _configuredText;
  String textKey = '';
  TextEndpoint get textEndpoint =>
      _configuredText ?? TextEndpoint(model: textModel);
  bool get externalText => textEndpoint.provider != TextProvider.bailian;
  bool get canWriteMinutes => (externalText ? textKey : key).isNotEmpty;
  bool get automaticReady => auto && key.isNotEmpty && canWriteMinutes;
  String get textDestination => externalText
      ? '${textEndpoint.provider.label}（${textEndpoint.uri!.authority}）'
      : '阿里云百炼';
  Future<void> finishWelcome() async {
    if (onboarded) return;
    onboarded = true;
    try {
      await save();
    } catch (_) {
      onboarded = false;
      notifyListeners();
      rethrow;
    }
  }

  bool _compressLongAudio = true;
  bool get compressLongAudio => _compressLongAudio;
  bool changingUpload = false;
  Future<void> setCompressLongAudio(bool enabled) async {
    if (changingUpload || enabled == _compressLongAudio) return;
    final previous = _compressLongAudio;
    changingUpload = true;
    _compressLongAudio = enabled;
    try {
      await save();
    } catch (_) {
      _compressLongAudio = previous;
      rethrow;
    } finally {
      changingUpload = false;
      notifyListeners();
    }
  }

  bool _encryptAudio = true;
  bool get encryptAudio => _encryptAudio;
  bool changingEncryption = false;
  Future<void> setAudioEncryption(bool enabled) async {
    if (changingEncryption || enabled == _encryptAudio) return;
    final previous = _encryptAudio;
    changingEncryption = true;
    _encryptAudio = enabled;
    try {
      await save();
    } catch (_) {
      _encryptAudio = previous;
      rethrow;
    } finally {
      changingEncryption = false;
      notifyListeners();
    }
  }

  bool migratedAutomatic = false;
  String skippedRelease = '';
  String asrModel = ModelCatalog.defaultAsr,
      textModel = ModelCatalog.defaultText;
  ImportProgress? importing;
  String busyLabel = '';
  bool backgroundProcessing = false;
  IosProcessing? _iosProcessing;
  String get processingHint =>
      _iosProcessing?.hint ??
      (backgroundProcessing
          ? '可切换应用，通知栏可查看进度。请勿强制停止声笺。'
          : '后台服务尚未启用，请保持应用在前台。');
  bool _endingCloud = false;

  /// Only keep a credential for the selected external service. It is bound
  /// to the exact URL, in a separate secure slot outside meeting backups.
  static const _externalSlot = 'minutes_endpoint_v1';
  String _binding(TextEndpoint endpoint) =>
      '${endpoint.provider.name}:${endpoint.uri}';

  Future<void> _writeSecret(TextEndpoint endpoint, String secret) async {
    if (endpoint.provider == TextProvider.bailian || secret.isEmpty) {
      await Vault.secure.delete(key: _externalSlot);
    } else {
      await Vault.secure.write(
        key: _externalSlot,
        value: jsonEncode({'binding': _binding(endpoint), 'key': secret}),
      );
    }
  }

  Future<void> setModels(
    String asr,
    String text, {
    TextEndpoint? endpoint,
    String secret = '',
  }) async {
    if (running || busy) throw Exception('请等待当前任务结束再更换模型');
    final next = endpoint ?? TextEndpoint(model: text);
    next.validate();
    final external = next.provider != TextProvider.bailian;
    if (!ModelCatalog.isAsr(asr) ||
        !ModelCatalog.isText(text) ||
        (!external && next.model != text) ||
        (external && (secret.trim().isEmpty || secret.trim() == key))) {
      throw Exception('请核对模型和凭据');
    }
    final previous = (asrModel, textModel, _configuredText, textKey, auto);
    final prevEndpoint = textEndpoint;
    final nextSecret = external ? secret.trim() : '';
    final changeSecret =
        (external || externalText) &&
        (_binding(next) != _binding(prevEndpoint) || nextSecret != textKey);
    if (changeSecret) await _writeSecret(next, nextSecret);
    if (next.identity != prevEndpoint.identity ||
        asr != asrModel ||
        changeSecret) {
      auto = false;
    }
    asrModel = asr;
    textModel = text;
    _configuredText = next;
    textKey = nextSecret;
    try {
      await save();
    } catch (_) {
      asrModel = previous.$1;
      textModel = previous.$2;
      _configuredText = previous.$3;
      textKey = previous.$4;
      auto = previous.$5;
      notifyListeners();
      if (changeSecret) await _writeSecret(prevEndpoint, textKey);
      rethrow;
    }
  }

  Future<LocalMinutesDraft> generateLocalMinutes(
    Meeting m,
    LocalMinutesJob job,
    void Function(String) progress,
  ) async {
    if (busy ||
        running ||
        recording != null ||
        m.pendingReview ||
        m.status == 'processing' ||
        m.status == 'recording' ||
        !meetings.contains(m)) {
      throw const ProcessingFailure('会议不可用或已有任务在执行，请稍后重试。');
    }
    // This is a preview. Do not persist transient progress, change a cloud
    // checkpoint, or expose the local result to exports before acceptance.
    _generatingLocal = true;
    notifyListeners();
    try {
      if (isIOS) await WakelockPlus.enable().catchError((_) {});
      final draft = await job.generate(m, markdownPrompt, progress);
      if (!meetings.contains(m)) throw const ProcessingFailure('会议已变化。');
      return draft;
    } finally {
      if (isIOS) await WakelockPlus.disable().catchError((_) {});
      _generatingLocal = false;
      notifyListeners();
    }
  }

  Future<void> replaceMarkdown(
    Meeting m,
    String next, {
    LocalMinutesDraft? generated,
  }) async {
    if (m.status == 'processing' || m.status == 'recording' || busy) {
      throw StateError('会议正在处理');
    }
    if (generated != null) {
      if (running || m.pendingReview || !meetings.contains(m)) {
        throw const ProcessingFailure('会议已变化或正在处理，请重新打开会议。');
      }
      generated.verify(m);
    } else if (next == m.markdown) {
      return;
    }
    final before = m.markdown;
    final history = m.markdownRevisions;
    final stale = m.markdownStale;
    final state = (
      status: m.status,
      stage: m.stage,
      progress: m.progress,
      error: m.error,
      checkpoint: m.checkpoint,
    );
    m.applyMarkdown(next);
    if (generated == null) {
      m.markdownStale = stale;
    } else {
      m.status = 'ready';
      m.stage = '纪要已生成';
      m.progress = 1;
      m.error = '';
      // Preserve ASR provenance. Only the superseded text job is retired.
      m.checkpoint = {...m.checkpoint}..remove('markdownJob');
    }
    try {
      await save();
    } catch (_) {
      m.markdown = before;
      m.markdownRevisions = history;
      if (generated != null) {
        m.markdownStale = stale;
        m.status = state.status;
        m.stage = state.stage;
        m.progress = state.progress;
        m.error = state.error;
        m.checkpoint = state.checkpoint;
      }
      notifyListeners();
      rethrow;
    }
  }

  ThemeMode theme = ThemeMode.system;
  final meetings = <Meeting>[];
  Pipeline? _active;
  Meeting? _activeMeeting;
  bool _pausedForEdit = false;

  // Called before editing transcript input, including display names in Markdown.
  void pauseForTranscriptEdit(Meeting m) {
    if (_activeMeeting != m || !m.transcriptionComplete) return;
    _pausedForEdit = true;
    _active?.cancel();
  }

  Future<void> updateSegment(
    Meeting m,
    Segment segment, {
    required String speaker,
    String? text,
  }) async {
    final oldSpeaker = segment.speaker;
    final oldOverlap = segment.overlap;
    final oldText = segment.text;
    final markdownStale = m.markdownStale;
    if (speaker != segment.speaker) {
      segment.speaker = speaker;
      segment.overlap = speaker == 'overlap';
    }
    if (text != null) segment.text = text;
    m.markTranscriptChanged();
    try {
      await save();
    } catch (_) {
      segment.speaker = oldSpeaker;
      segment.overlap = oldOverlap;
      segment.text = oldText;
      m.markdownStale = markdownStale;
      notifyListeners();
      rethrow;
    }
  }

  bool _generatingLocal = false;
  bool get running =>
      _active != null || _endingCloud || _generatingLocal || journal.occupied;
  Meeting? recording;
  String micState = 'idle', micError = '';
  double level = 0;
  Future<void>? _queue;
  // The final document and progress reach the vault together, before the
  // background service is torn down. A restart there must not suggest paying
  // to regenerate a document which has already committed successfully.
  static void _recoverInterrupted(Meeting m) {
    if (m.status != 'processing') return;
    if (m.progress == 1 && m.markdown.isNotEmpty && m.stage == '纪要已生成') {
      m.status = 'ready';
      m.error = '';
    } else {
      m.status = 'failed';
      m.error = '上次处理被中断，可从已保存的步骤继续';
    }
  }

  Future<void> init({String? libraryPath}) async {
    final path = libraryPath ?? await initializeLibrary();
    root = '$path/audio';
    db = await Vault.open(path);
    final rows = await db.readAll();
    journal.restore(rows);
    if (supportsOfflineModels) await journal.recover();
    final options = rows.remove('_settings') ?? {};
    offlineIntroShown = options['offlineIntroShown'] == true;
    onboarded =
        options['onboarded'] == true ||
        (options['onboarded'] == null &&
            (rows.isNotEmpty || options.isNotEmpty));
    _demos.acknowledged = options['webDemosAcknowledged'] == true;
    promptHintShown = options['promptHintShown'] == true;
    _loadMinuteSettings(options);
    theme = ThemeMode.values.byName(options['theme'] ?? 'system');
    workspace = options['workspace'] ?? '';
    auto = options['auto'] == true;
    autoUpdateCheck = options['autoUpdateCheck'] != false;
    _compressLongAudio = options['compressLongAudio'] != false;
    _encryptAudio = options['encryptAudio'] != false;
    skippedRelease = options['skippedRelease'] ?? '';
    final asr = options['asrModel'] as String?;
    final text = options['textModel'] as String?;
    if (asr != null && ModelCatalog.isAsr(asr)) asrModel = asr;
    // Old automatic processing could be limited to anonymous speaker IDs.
    // Sending display names and a custom prompt requires a fresh opt-in.
    if (auto && (asr == null || options['defaultMinuteMode'] != 'markdown')) {
      auto = false;
      migratedAutomatic = true;
    }
    if (text != null && ModelCatalog.isText(text)) textModel = text;
    // Do not silently switch the billing model of an automatic job.
    if ((asr != null && asr != asrModel) ||
        (text != null && text != textModel)) {
      if (auto) migratedAutomatic = true;
      auto = false;
    }
    if (options['textEndpoint'] case final Map config) {
      try {
        final next = TextEndpoint.fromJson(config);
        next.validate();
        if (next.provider == TextProvider.bailian && next.model != textModel) {
          throw const FormatException();
        }
        _configuredText = next;
        if (externalText) {
          final raw = await Vault.secure.read(key: _externalSlot);
          if (raw != null) {
            final data = jsonDecode(raw);
            if (data['binding'] == _binding(next)) {
              textKey = data['key'] as String;
            }
          }
          if (textKey.isEmpty) auto = false;
        }
      } catch (_) {
        if (auto) migratedAutomatic = true;
        auto = false;
      }
    }
    notice = options['notice'] == true;
    key = await Vault.secure.read(key: 'bailian') ?? '';
    // Excluding this legacy row from the next replacement deletes it from
    // the encrypted database, regardless of whether the user enrolled a voice.
    rows.remove('_voices');
    if (isBrowser && key.isEmpty) auto = false;
    for (final j in rows.values) {
      final m = Meeting.fromJson(j, root);
      if (isBrowser) _demos.register(m, j, options);
      _recoverInterrupted(m);
      meetings.add(m);
    }
    meetings.sort((a, b) => b.created.compareTo(a.created));
    if (supportsAudio) {
      await syncMic();
      for (final m in meetings.toList()) {
        if (m.status == 'recording' && m != recording) {
          try {
            m.ms =
                await audio.invokeMethod<int>('recover', {'dir': m.dir}) ?? 0;
          } catch (_) {
            // A failed authenticated read must not delete the meeting or
            // its audio. Allow recovery to be retried on the next open.
            if (isBrowser) rethrow;
            m.ms = 0;
          }
          if (m.ms == 0) {
            meetings.remove(m);
          } else {
            m.status = 'local';
            m.pendingReview = true;
          }
        }
      }
    }
    await save();
  }

  Future<void> save() {
    notifyListeners();
    final records = <String, String>{
      '_settings': jsonEncode({
        'theme': theme.name,
        ..._minuteSettings,
        'onboarded': onboarded,
        if (offlineIntroShown) 'offlineIntroShown': true,
        if (isBrowser) ..._demos.preferences(meetings),
        'promptHintShown': promptHintShown,
        'textEndpoint': textEndpoint.toJson(),
        'auto': auto,
        'autoUpdateCheck': autoUpdateCheck,
        'compressLongAudio': compressLongAudio,
        'encryptAudio': encryptAudio,
        'skippedRelease': skippedRelease,
        'asrModel': asrModel,
        'textModel': textModel,
        'workspace': workspace,
        'notice': notice,
      }),
      ...journal.records(),
      for (final m in meetings) m.id: jsonEncode(m.toJson()),
    };
    return _serializeWrite(() async {
      await db.replace(records);
      if (usageWriteFailed) {
        usageWriteFailed = false;
        notifyListeners();
      }
    });
  }

  Future<void> saveJournal(
    Map<String, String> rows, [
    List<String> deleted = const [],
  ]) => _serializeWrite(() => db.patch(rows, deleted));

  Future<void> _serializeWrite(Future<void> Function() task) {
    final write = (_queue ?? Future<void>.value()).then((_) => task());
    final tail = write.catchError((_) {});
    _queue = tail;
    return write.whenComplete(() {
      if (identical(_queue, tail)) _queue = null;
    });
  }

  Future<void> setKey(String next, String id) async {
    if (next.isNotEmpty && next == textKey) {
      throw const ProcessingFailure('百炼与外部纪要服务需要分别设置密钥');
    }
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
    final index = meetings.indexOf(m);
    if (index < 0) return;
    meetings.removeAt(index);
    try {
      await save();
    } catch (_) {
      meetings.insert(index.clamp(0, meetings.length), m);
      notifyListeners();
      rethrow;
    }
    _demos.forget(m);
    await removeAudio(m.dir);
  }

  Future<Uint8List> read(Meeting m, int start, int end) async =>
      (await audio.invokeMethod<Uint8List>('read', {
        'dir': m.dir,
        'start': start,
        'end': end,
      }))!;
  Meeting _fresh(bool? encrypted) {
    final id = newId();
    return Meeting(
      id: id,
      title: '${DateFormat('M月d日 HH:mm').format(DateTime.now())} 会议',
      dir: '$root/$id',
      audioEncrypted: encrypted ?? encryptAudio,
    );
  }

  Future<void> cancelImport() async {
    final current = importing;
    if (current == null || !current.canCancel) return;
    final stopping = ImportProgress(
      cancelling: true,
      encrypted: current.encrypted,
    );
    importing = stopping;
    notifyListeners();
    try {
      await audio.invokeMethod<void>('cancelImport');
    } catch (_) {
      if (identical(importing, stopping)) {
        importing = current;
        notifyListeners();
        throw Exception('暂时无法取消，请稍后重试');
      }
    }
  }

  Future<Meeting?> import({bool shared = false, bool? encrypted}) async {
    if (busy || running || recording != null || changingEncryption) return null;
    final m = _fresh(encrypted);
    final pending = '$root/.importing/${m.id}';
    var committed = false;
    busy = true;
    importing = ImportProgress(shared: shared, encrypted: m.audioEncrypted);
    notifyListeners();
    final elapsed = Stopwatch();
    bool polling = false, finished = false;
    Future<void> poll() async {
      if (finished || polling) return;
      polling = true;
      try {
        final snapshot = await audio.invokeMapMethod<String, dynamic>(
          'importStatus',
        );
        if (finished || snapshot == null) return;
        final next = importing!.update(snapshot, elapsed.elapsedMilliseconds);
        if (!identical(next, importing)) {
          if (!elapsed.isRunning && next.started) elapsed.start();
          importing = next;
          notifyListeners();
        }
      } on PlatformException {
        // Progress is best effort. The import call owns the terminal result.
      } on MissingPluginException {
        // Older platform channels have no progress method.
      } finally {
        polling = false;
      }
    }

    final ticker = Timer.periodic(
      const Duration(milliseconds: 450),
      (_) => unawaited(poll()),
    );
    try {
      final result = await audio.invokeMapMethod<String, dynamic>(
        shared ? 'importShare' : 'pick',
        {
          'dir': pending,
          'autoProcess': automaticReady,
          'encrypted': m.audioEncrypted,
        },
      );
      finished = true;
      if (result == null) return null;
      importing = ImportProgress(saving: true, encrypted: m.audioEncrypted);
      m.ms = result['ms'];
      m.title = (result['name'] as String).replaceFirst(
        RegExp(r'\.[^.]+$'),
        '',
      );
      if (m.title.trim().isEmpty) m.title = '导入的录音';
      await commitImport(pending, m.dir);
      committed = true;
      meetings.insert(0, m);
      try {
        await save();
      } catch (_) {
        meetings.remove(m);
        await removeAudio(m.dir);
        rethrow;
      }
      return m;
    } finally {
      finished = true;
      ticker.cancel();
      elapsed.stop();
      try {
        if (!committed) await discardPending(pending);
      } finally {
        importing = null;
        busy = false;
        busyLabel = '';
        notifyListeners();
      }
    }
  }

  bool _syncing = false;
  int _micEpoch = 0;
  Future<Meeting?> syncMic([Map<String, dynamic>? snapshot]) async {
    if (_syncing && snapshot == null) return null;
    final epoch = ++_micEpoch;
    _syncing = true;
    try {
      final data =
          snapshot ?? (await audio.invokeMapMethod<String, dynamic>('status'))!;
      if (epoch != _micEpoch) return null;
      if (data['journal'] == true) {
        // An Android activity may be recreated while its service still owns
        // the microphone. A fresh UI must never silently extend consent.
        if (!journal.active && !journal.changing) {
          if (data['state'] != 'idle') await audio.invokeMethod('stop');
          await audio.invokeMethod('ack');
          journal.error = '上次长录音已中断，已保存的语音仍可查看';
        }
        return null;
      }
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
        if (m.ms <= 0) {
          meetings.remove(m);
        } else {
          m.pendingReview = true;
        }
        await save();
        await audio.invokeMethod('ack');
        return m.ms > 0 ? m : null;
      }
      recording = m;
      notifyListeners();
      return null;
    } finally {
      if (epoch == _micEpoch) _syncing = false;
    }
  }

  Future<void> start({bool? encrypted}) async {
    if (busy ||
        recording != null ||
        changingEncryption ||
        journal.active ||
        journal.changing) {
      return;
    }
    busy = true;
    busyLabel = '正在启动麦克风';
    final m = _fresh(encrypted)..status = 'recording';
    meetings.insert(0, m);
    try {
      await save();
      await audio.invokeMethod('start', {
        'dir': m.dir,
        'encrypted': m.audioEncrypted,
      });
      await syncMic();
    } catch (_) {
      if (recording == null) {
        meetings.remove(m);
        await save();
      }
      rethrow;
    } finally {
      busy = false;
      busyLabel = '';
      notifyListeners();
    }
  }

  Future<Meeting?> stop() async {
    if (busy || recording == null) return null;
    ++_micEpoch;
    _syncing = false;
    busy = true;
    busyLabel = recording!.audioEncrypted ? '正在加密保存录音' : '正在保存本机录音';
    notifyListeners();
    try {
      final state = await audio.invokeMapMethod<String, dynamic>('stop');
      return await syncMic(state);
    } finally {
      busy = false;
      busyLabel = '';
      notifyListeners();
    }
  }

  String estimate(
    Meeting m, {
    bool textOnly = false,
    String? asr,
    String? prompt,
  }) {
    textOnly = textOnly || m.transcriptionComplete;
    if (externalText) {
      final price = ModelCatalog.perMinute(asr ?? asrModel);
      final speech = !textOnly && price != null
          ? '转写约 ¥${(price * m.ms / 60000).toStringAsFixed(4)}。'
          : '';
      return '$speech文字推理由$textDestination 按实际用量结算，未计入估价';
    }
    final text = Pipeline.markdownEstimate(
      m,
      textEndpoint,
      prompt ?? markdownPrompt,
    );
    final speech = textOnly ? 0.0 : ModelCatalog.perMinute(asr ?? asrModel);
    if (text == null || speech == null) return '暂无完整估价，以百炼账单为准';
    final total = text + speech * m.ms / 60000;
    return '预计约 ¥${total.toStringAsFixed(4)}（含提示词及预计输出）';
  }

  Future<void> process(
    BuildContext context,
    Meeting m, {
    bool regenerate = false,
    bool automatic = false,
    bool resubmit = false,
    bool offline = false,
    OfflineGrant? grant,
  }) async {
    if (grant != null &&
        (!offline ||
            !offlineModels.ready ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed ||
            ModalRoute.of(context)?.isCurrent != true ||
            !grant.consume(this, m, offlineModels.generation))) {
      return;
    }
    if (running || busy) {
      toast(context, '已有任务在执行，请稍后重试');
      return;
    }
    if (m.pendingReview ||
        (automatic && (m.quiet || m.archived || !automaticReady))) {
      return;
    }
    if (regenerate && (m.segments.isEmpty || !m.transcriptionComplete)) {
      toast(context, '请先转写录音');
      return;
    }
    final textOnly = regenerate || m.transcriptionComplete;
    if (offline &&
        (automatic ||
            textOnly ||
            resubmit ||
            m.checkpoint['taskId'] != null ||
            !(isAndroid || isIOS))) {
      return;
    }
    if (!offline && key.isEmpty && (!textOnly || !externalText)) {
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
    if (!offline && !canWriteMinutes) {
      toast(context, '请在设置的「模型与费用」中重新验证纪要服务密钥');
      return;
    }
    final endpoint = textEndpoint;
    final target = textDestination;
    final offset = Pipeline.speechOffset(m);
    final remaining = m.ms - offset;
    final hasTask = !textOnly && m.checkpoint['taskId'] != null;
    final resume = hasTask && !resubmit;
    if (!offline && !textOnly && remaining > 7200000) {
      toast(context, '整场分人最多支持 2 小时。录音已保存在本机，未上传。');
      return;
    }
    final tooLong =
        !textOnly && remaining > ModelCatalog.maxAudioMinutes(asrModel) * 60000;
    final selection = hasTask || tooLong ? ModelCatalog.filetransAsr : asrModel;
    final chooseUpload =
        supportsUploadChoice &&
        !textOnly &&
        !resume &&
        selection == ModelCatalog.filetransAsr &&
        remaining >= 300000;
    var compress = isBrowser || (chooseUpload && compressLongAudio);
    final modelChanged =
        !regenerate && Pipeline.modelsChanged(m, selection, endpoint);
    final prompt = markdownPrompt;
    var review = offline;
    if (offline) {
      final accepted =
          grant != null ||
          await confirm(
            context,
            '在本机离线转写？',
            'VoxWeave 将在本机区分发言人并生成逐字稿，'
                '无需密钥，录音和文字都留在设备上。长录音处理时间较长，请留意后台处理提示。'
                '完成后可核对逐字稿，再决定是否生成纪要。云端生成需另行确认发送文字。',
            '离线转写',
          );
      if (!accepted ||
          recording != null ||
          m.pendingReview ||
          m.transcriptionComplete ||
          m.checkpoint['taskId'] != null) {
        return;
      }
    } else if (!automatic ||
        modelChanged ||
        tooLong ||
        resubmit ||
        m.markdown.isNotEmpty) {
      final modelInfo = '${endpoint.model} · 推理强度 ${endpoint.effortLabel}';
      final models = textOnly
          ? '纪要 · $modelInfo'
          : '转写 · $selection\n纪要 · $modelInfo';
      final accepted = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) {
            final job = m.checkpoint['markdownJob'];
            final snapshot =
                !regenerate &&
                    !modelChanged &&
                    job is Map &&
                    job['prompt'] is String
                ? job['prompt'] as String
                : prompt;
            final fee = estimate(
              m,
              textOnly: textOnly || resume,
              asr: selection,
              prompt: snapshot,
            );
            final summary = [
              if (resubmit) '将放弃原任务编号并重新上传，可能重复计费。请先核对原任务状态。',
              '$fee。费用随实际用量和重试变化，以服务方账单为准。',
            ].join('\n\n');
            final body = [
              if (tooLong && !hasTask)
                '当前模型最多支持 ${ModelCatalog.maxAudioMinutes(asrModel)} 分钟。本次可改用整场转写，保留原设置。',
              if (m.quiet && !textOnly && !resume)
                '本机未检测到明显人声，转写可能没有结果且仍会计费。建议先回听录音。',
              if (m.markdown.isNotEmpty)
                '生成成功后将替换现有纪要，包括手动修改和对话修订。原文可在历史版本中恢复。',
              '逐字稿、发言人显示名、时间和系统提示词将发送至$target。请确认已获授权。',
              if (snapshot != prompt) '继续任务会沿用上次的系统提示词。如需使用新提示词，请重新生成。',
              if (isBrowser &&
                  !textOnly &&
                  !resume &&
                  remaining >= 300000 &&
                  selection == ModelCatalog.filetransAsr)
                '浏览器将在本地压缩为 MP3 后上传，约 22 MB/小时。请保持页面打开。',
              if (modelChanged) '已有逐字稿将保留。更换纪要模型可能重新处理文字。',
              if (textOnly)
                '仅发送文字至$target，无需重新上传或转写录音。'
              else if (resume)
                '沿用已提交的云端任务，不会重新上传。以上仅估算纪要费用，已提交的转写另行结算。结果链接有效期 24 小时。'
              else ...[
                if (offset > 0) '仅转写旧任务中未完成的录音，新增发言人编号与此前分开。',
                if (selection == ModelCatalog.filetransAsr)
                  '将录音作为一个文件上传至百炼临时存储，链接有效期 48 小时。请确保已获参会人授权。'
                else
                  '将整段录音发送至百炼，请确保已获参会人授权。',
                if (m.status == 'failed' && !resubmit) '超时未确认的请求可能重复计费。',
              ],
            ].join('\n\n');
            return AlertDialog(
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 24,
              ),
              title: Text(
                resubmit
                    ? '重新提交并计费？'
                    : resume
                    ? '继续查询原任务？'
                    : tooLong
                    ? '本次改用整场转写？'
                    : modelChanged
                    ? '确认更换处理模型？'
                    : regenerate
                    ? '重新生成纪要？'
                    : '开始云端处理？',
              ),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(models),
                      const SizedBox(height: 8),
                      if (chooseUpload)
                        _uploadChoice(
                          remaining,
                          compress,
                          summary,
                          (v) => compress = v,
                        )
                      else
                        Text(summary),
                      if (!textOnly)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: const Text('转写后先核对发言人'),
                          subtitle: const Text('暂停在逐字稿，确认后再生成纪要'),
                          value: review,
                          onChanged: (v) => update(() => review = v ?? false),
                        ),
                      const Divider(height: 24),
                      Text(body),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(resubmit ? '重新提交' : '确认处理'),
                ),
              ],
            );
          },
        ),
      );
      if (accepted != true) return;
    }
    if (running || busy || !meetings.contains(m) || !context.mounted) return;
    if (textEndpoint.identity != endpoint.identity) return;
    m.archived = false;
    if (regenerate) Pipeline.resetMinutes(m);
    if (resubmit) m.checkpoint.remove('taskId');
    m.status = 'processing';
    m.error = '';
    m.stage = '准备处理会议';
    m.progress = 0;
    Timer? watchdog, streamRefresh;
    bool serviceLost = false, pending = false, completed = false;
    final calls = <UsageRecord>[];
    final usage = usageSession(
      m,
      onRecord: (record) => UsageRecord.upsert(calls, record),
    );
    try {
      final p = offline
          ? Pipeline.offline()
          : Pipeline(
              key: key,
              workspace: workspace,
              asrModel: selection,
              textModel: textModel,
              textEndpoint: endpoint,
              textKey: textKey,
            );
      _active = p;
      _activeMeeting = m;
      if (isIOS) _iosProcessing = IosProcessing(newId());
      notifyListeners();
      if (_iosProcessing case final ios?) {
        await ios.start(
          offline: offline,
          textOnly: textOnly,
          review: review,
          onExpired: () {
            if (_active != p) return;
            serviceLost = true;
            p.cancel();
          },
        );
        backgroundProcessing = ios.continued;
      } else if (isAndroid) {
        try {
          backgroundProcessing =
              await audio.invokeMethod<bool>('processingStart') ?? false;
        } on PlatformException {
          backgroundProcessing = false;
        }
      }
      if (isAndroid && backgroundProcessing) {
        watchdog = Timer.periodic(const Duration(seconds: 12), (_) async {
          if (pending || _active != p) return;
          pending = true;
          try {
            final active = await audio.invokeMethod<bool>('processingActive');
            if (active == false && _active == p) {
              serviceLost = true;
              p.cancel();
            }
          } on PlatformException {
            // An unavailable progress channel shouldn't invalidate the checkpoint.
          } finally {
            pending = false;
          }
        });
      } else if (!backgroundProcessing) {
        await WakelockPlus.enable().catchError((_) {});
      }
      await save();
      Future<void> updateProgress() async {
        if (_iosProcessing case final ios?) {
          await ios.update(m.stage, m.progress);
        } else if (backgroundProcessing) {
          try {
            await audio.invokeMethod<void>('processingUpdate', {
              'stage': m.stage,
              'percent': (m.progress * 100).floor().clamp(0, 100),
            });
          } on PlatformException {
            // Progress notification is best effort.
          }
        }
      }

      await p.run(
        m,
        read: (a, b) => read(m, a, b),
        usage: usage,
        compressLongAudio: compress,
        nativeAac: isAndroid,
        refresh: () async {
          notifyListeners();
          await updateProgress();
        },
        save: () async {
          await save();
          await updateProgress();
        },
        allowModelChange: !offline && modelChanged,
        markdownPrompt: prompt,
        stopAfterTranscription: review,
        onMarkdownDelta: (chunk) {
          if (_active != p) return;
          _markdownStream.write(chunk);
          _iosProcessing?.streaming(_markdownStream.length, m.progress);
          streamRefresh ??= Timer(const Duration(milliseconds: 100), () {
            streamRefresh = null;
            if (_active == p) notifyListeners();
          });
        },
      );
      m.status = review ? 'transcribed' : 'ready';
      completed = true;
    } catch (e) {
      if (_pausedForEdit) {
        m.status = 'transcribed';
        m.stage = '转写已完成';
        m.progress = .71;
        m.error = '';
      } else {
        m.status = 'failed';
        m.error = !serviceLost
            ? issue(e)
            : isIOS
            ? '后台处理已取消或到期，可从已保存的步骤继续'
            : '后台服务已被系统停止，已保存进度，请回到应用继续处理';
      }
    } finally {
      watchdog?.cancel();
      streamRefresh?.cancel();
      _markdownStream.clear();
      _endingCloud = true;
      _active = null;
      _activeMeeting = null;
      _pausedForEdit = false;
      if (isAndroid) {
        try {
          await audio.invokeMethod<void>('processingEnd');
        } on PlatformException {
          // The service may have already been stopped by Android.
        }
      }
      if (!backgroundProcessing) {
        await WakelockPlus.disable().catchError((_) {});
      }
      backgroundProcessing = false;
      final hint =
          completed &&
          !review &&
          onCompleted != null &&
          shouldShowPromptHint(m);
      var saved = true;
      if (hint) promptHintShown = true;
      try {
        await save();
      } catch (_) {
        if (hint) promptHintShown = false;
        if (context.mounted) toast(context, '任务状态未能保存，请检查可用空间，重试前核对已有结果');
        saved = false;
      } finally {
        // Keep the iOS execution grant until the final vault write settles.
        await _iosProcessing?.finish(
          success: saved && completed,
          review: review,
        );
        _iosProcessing = null;
        _endingCloud = false;
        notifyListeners();
      }
      if (saved && completed) onCompleted?.call(m, calls, review, hint);
    }
  }

  void cancel() => _active?.cancel();
  Future<bool> backup(String password, {required bool restore}) async {
    if (busy || running || recording != null) throw Exception('请先结束当前任务');
    busy = true;
    busyLabel = restore ? '正在恢复加密备份' : '正在创建加密备份';
    notifyListeners();
    try {
      if (!restore) {
        final data = jsonEncode({
          'version': 1,
          if (_minuteSettingsConfigured) 'minuteSettings': _minuteSettings,
          'meetings': meetings.map((m) => m.toJson()).toList(),
        });
        return await audio.invokeMethod<bool>('backup', {
              'password': password,
              'dirs': {for (final m in meetings) m.id: m.dir},
              'metadata': data,
            }) ??
            false;
      }
      final staging = '$root/restore_${newId()}';
      var saved = false;
      final imported = <Meeting>[];
      try {
        final raw = await audio.invokeMethod<String>('restore', {
          'password': password,
          'root': staging,
          if (isBrowser) 'existing': meetings.map((m) => m.id).toList(),
        });
        if (raw == null) return false;
        final data = jsonDecode(raw);
        if (data['version'] != 1) throw const FormatException('不支持此备份');
        for (final j in data['meetings']) {
          // Native backup restore always creates an encrypted vault, even
          // when the original audio was stored without app-level encryption.
          final m = Meeting.fromJson({
            ...j as Map<String, dynamic>,
            'audioEncrypted': true,
          }, root);
          _recoverInterrupted(m);
          if (meetings.any((e) => e.id == m.id) ||
              imported.any((e) => e.id == m.id)) {
            continue;
          }
          if (await restoreAudio('$staging/${m.id}', m.dir)) imported.add(m);
        }
        final previous = _minuteSettings;
        final preferences = data['minuteSettings'];
        // Never replace local preferences, credentials or cloud consent.
        if (!_minuteSettingsConfigured && preferences is Map && !auto) {
          _loadMinuteSettings(preferences);
        }
        meetings.addAll(imported);
        meetings.sort((a, b) => b.created.compareTo(a.created));
        try {
          await save();
          saved = true;
        } catch (_) {
          meetings.removeWhere(imported.contains);
          _loadMinuteSettings(previous);
          rethrow;
        }
        return true;
      } finally {
        await finishRestore(staging, saved, imported.map((m) => m.dir));
      }
    } finally {
      busy = false;
      busyLabel = '';
      notifyListeners();
    }
  }
}
