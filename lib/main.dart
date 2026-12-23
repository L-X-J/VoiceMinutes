import 'dart:async';

import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import 'ai/offline_models.dart';
import 'audio_storage.dart';
import 'onboarding.dart';
import 'transitions.dart';
import 'detail.dart';
import 'export_preview.dart';
import 'revision.dart';
import 'ui/desktop_window.dart';
import 'ui/offline_models.dart';
import 'import_progress.dart';
import 'updates.dart';
import 'models.dart';
import 'recorder.dart';
import 'settings.dart';
import 'store.dart';
import 'platforms/bridge.dart' hide audio;
import 'ui/split_view.dart';
import 'ui/usage_details.dart';

part 'ui/workspace.dart';
part 'ui/browser_routes.dart';

final _state = ChangeNotifierProvider<Store>((ref) => store);
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    if (isBrowser) await BrowserContextMenu.disableContextMenu();
    await store.init();
    assert(() {
      if (isIOS && const bool.fromEnvironment('VM_LAUNCH_CHECK')) {
        confirmLibraryReady(store.root);
      }
      return true;
    }());
    runApp(const ProviderScope(child: VoiceMinutes()));
  } catch (error, stack) {
    var diagnostic = '';
    assert(() {
      // Only log source locations from this package, never exception text,
      // paths on the device, credentials or database content.
      final locations = RegExp(r'package:voiceminutes/([a-z_/.]+:\d+)')
          .allMatches(stack.toString())
          .take(3)
          .map((m) => m[1])
          .join(' ');
      final code = error is PlatformException && error.details is int
          ? error.details as int
          : 0;
      if (const bool.fromEnvironment('VM_LAUNCH_CHECK')) {
        diagnostic = 'VM_LIBRARY_FAILED ${error.runtimeType} $code $locations';
      }
      return true;
    }());
    runApp(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(36),
                child: Text(
                  diagnostic.isNotEmpty
                      ? diagnostic
                      : isBrowser
                      ? '无法打开本地资料库\n\n请检查浏览器是否允许站点存储、剩余空间和网络。如有其他声笺页面，请先关闭再重试。请勿清理站点数据，原有录音可能无法恢复。'
                      : '无法打开本地资料库\n\n请先解锁设备，检查剩余空间后重新启动声笺。请勿卸载或清除数据，以免录音丢失。',
                  style: TextStyle(fontFamily: isBrowser ? 'VM Sans' : null),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

ThemeData appTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff007e72),
        brightness: b,
      ).copyWith(
        primary: dark ? const Color(0xff72ddc9) : const Color(0xff006e64),
        onPrimary: dark ? const Color(0xff003831) : Colors.white,
        surface: dark ? const Color(0xff202322) : Colors.white,
        onSurface: dark ? const Color(0xfff3f4f3) : const Color(0xff171716),
        surfaceContainerLow: dark
            ? const Color(0xff252927)
            : const Color(0xfff3f4f3),
        onSurfaceVariant: dark
            ? const Color(0xffbac1bd)
            : const Color(0xff616764),
        outlineVariant: dark ? Colors.white12 : const Color(0xffe6e8e6),
      );
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: isBrowser ? 'VM Sans' : null,
  );
  final bg = dark ? const Color(0xff141615) : const Color(0xfff6f6f5);
  return base.copyWith(
    pageTransitionsTheme: appPageTransitions,
    scaffoldBackgroundColor: bg,
    appBarTheme: AppBarThemeData(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: isBrowser ? 'VM Sans' : null,
        fontSize: 21,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      space: 1,
      thickness: 0.7,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: scheme.surfaceContainerLow,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(56, 48)),
    ),
    cardTheme: CardThemeData(
      margin: EdgeInsets.zero,
      color: scheme.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: scheme.outlineVariant, width: 0.7),
      ),
    ),
  );
}

class VoiceMinutes extends ConsumerWidget {
  const VoiceMinutes({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => isBrowser
      ? MaterialApp.router(
          title: '声笺 VoiceMinutes',
          debugShowCheckedModeBanner: false,
          themeMode: ref.watch(_state.select((s) => s.theme)),
          theme: appTheme(Brightness.light),
          darkTheme: appTheme(Brightness.dark),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          routerDelegate: _routes,
          routeInformationParser: const _LocationParser(),
        )
      : MaterialApp(
          title: '声笺',
          debugShowCheckedModeBanner: false,
          themeMode: ref.watch(_state.select((s) => s.theme)),
          theme: appTheme(Brightness.light),
          darkTheme: appTheme(Brightness.dark),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          routes: {'/key': (_) => const KeyPage()},
          home: const _EntryPage(),
        );
}

class _EntryPage extends StatefulWidget {
  const _EntryPage();
  @override
  State<_EntryPage> createState() => _EntryPageState();
}

class _EntryPageState extends State<_EntryPage> {
  bool _done = store.onboarded || store.recording != null;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (isBrowser && !_done) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        await showBrowserWelcome(context);
        if (mounted) await _finish();
      });
    }
  }

  Future<void> _finish() async {
    if (_saving) return;
    _saving = true;
    try {
      await store.finishWelcome();
    } catch (_) {
      if (mounted) toast(context, '未能记录引导进度，下次启动会再次显示');
    }
    if (mounted) setState(() => _done = true);
  }

  @override
  Widget build(BuildContext context) => PageSwitch(
    child: _done || isBrowser
        ? const LibraryPage()
        : OnboardingPage(onFinish: _finish),
  );
}

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});
  @override
  State<LibraryPage> createState() => _LibraryState();
}

class _LibraryState extends State<LibraryPage> with WidgetsBindingObserver {
  void _update(VoidCallback callback) => setState(callback);
  final _searchFocus = FocusNode();
  StreamSubscription<void>? _drops;
  String? _selected;
  bool _collapsed = false;
  bool _desktop(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= 750;
  bool library = false, sharedBusy = false, recorderOpen = false;
  final query = TextEditingController();
  String filter = '全部';
  DateTime? date;
  Timer? timer;
  bool reviewing = false;
  bool _startupDone = false, _introducing = false, _preparing = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (supportsOfflineModels) {
      offlineModels.addListener(_modelChanged);
      offlineModels.attach();
    }
    // The library outlives the detail route, including when the user switches
    // meetings while a background job finishes. Resolve the active navigator
    // again when the user taps an action.
    store.onCompleted = (meeting, mode, calls, transcriptionOnly, hint) async {
      // A notice hidden behind a desktop route could expire before the
      // user sees it. Deliver it after the active document window closes.
      if (isBrowser) {
        while (mounted && _routes._window != null) {
          await _routes._window!.closed.future;
        }
      }
      if (!mounted || !store.meetings.contains(meeting)) return;
      final nav = Navigator.of(context);
      showTaskNotice(
        context,
        meeting,
        mode,
        calls,
        transcriptionOnly,
        hint,
        openSettings: () {
          if (nav.mounted && nav.overlay != null) {
            showMinuteSettings(nav.overlay!.context);
          }
        },
      );
    };
    if (isBrowser) {
      _routes.addListener(_onRoute);
      _onRoute();
      _drops = fileDrops.listen((_) {
        if (!mounted) return;
        if (ModalRoute.of(context)?.isCurrent != true ||
            store.running ||
            store.busy ||
            store.recording != null) {
          unawaited(audio.invokeMethod<void>('discardShare'));
          toast(context, '请先回到会议库并结束当前任务，再拖入文件');
        } else {
          unawaited(incoming());
        }
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (mounted) {
        try {
          if (store.recording != null) {
            await record();
          } else {
            if (store.migratedAutomatic) {
              toast(context, '原模型已不在可选列表，自动处理已暂停。请在设置中核对模型和费用后重新开启。');
            }
            final pending = _pending;
            if (pending != null) {
              await _review(pending, automatic: false);
              return;
            }
            await incoming();
            if (isAndroid &&
                mounted &&
                store.autoUpdateCheck &&
                ModalRoute.of(context)?.isCurrent == true) {
              await checkUpdates(context, manual: false);
            }
          }
        } finally {
          _startupDone = true;
          if (mounted) _offerModels();
        }
      }
    });
    timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted ||
          recorderOpen ||
          reviewing ||
          sharedBusy ||
          store.busy ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      try {
        if (store.recording != null) {
          final ended = await store.syncMic();
          if (ended != null) await _review(ended);
        } else if (_pending case final m?) {
          await _review(m, automatic: false);
        } else {
          _offerModels();
        }
      } catch (_) {}
    });
  }

  void _modelChanged() {
    if (!mounted) return;
    if (_preparing && offlineModels.ready) {
      toast(context, '离线转写已就绪');
    }
    _preparing = offlineModels.active;
    if (offlineModels.takeOpenRequest()) {
      unawaited(showModelProgress(context));
    }
  }

  Future<void> _offerModels() async {
    if (!supportsOfflineModels ||
        !_startupDone ||
        _introducing ||
        store.offlineIntroShown ||
        !store.onboarded ||
        offlineModels.state != ModelState.idle ||
        library ||
        _selected != null ||
        recorderOpen ||
        reviewing ||
        sharedBusy ||
        store.running ||
        store.busy ||
        _pending != null ||
        store.recording != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _introducing = true;
    try {
      final choice = showOfflineIntro(context, automatic: store.auto);
      // Record the presentation, including dismissal via Back or a scrim tap.
      // A deferred recommendation must not consume the single presentation.
      store.offlineIntroShown = true;
      unawaited(
        store.save().catchError((_) {
          if (mounted) toast(context, '未能保存引导记录，下次启动可能再次显示');
        }),
      );
      final result = await choice;
      if (!mounted) return;
      if (result == IntroChoice.settings) {
        _settings();
      } else if (result == IntroChoice.download) {
        unawaited(offlineModels.start());
        await showModelProgress(context);
      }
    } finally {
      _introducing = false;
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    if (supportsOfflineModels) {
      offlineModels.removeListener(_modelChanged);
      offlineModels.detach();
    }
    WidgetsBinding.instance.removeObserver(this);
    store.onCompleted = null;
    if (isBrowser) _routes.removeListener(_onRoute);
    _drops?.cancel();
    _searchFocus.dispose();
    query.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(incoming());
  }

  Meeting? get _pending =>
      store.meetings.where((m) => m.pendingReview).firstOrNull;

  Future<void> _review(Meeting m, {bool automatic = true}) async {
    if (!mounted ||
        reviewing ||
        !m.pendingReview ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    reviewing = true;
    final autoStart = automatic && store.automaticReady && !store.running;
    try {
      final view = await reviewRecording(context, m, automatic: autoStart);
      if (mounted && view && !m.pendingReview && store.meetings.contains(m)) {
        open(m, fresh: autoStart);
      }
    } catch (_) {
      if (mounted) toast(context, '录音已保留，稍后可继续确认');
    } finally {
      reviewing = false;
    }
  }

  Future<void> incoming() async {
    if (!supportsAudio ||
        reviewing ||
        sharedBusy ||
        store.running ||
        store.busy ||
        store.recording != null) {
      return;
    }
    sharedBusy = true;
    try {
      if ((await audio.invokeMethod<bool>('hasShare')) == true && mounted) {
        final encrypted = await chooseSharedAudio(
          context,
          encrypted: store.encryptAudio,
          autoProcess: store.automaticReady,
          textDestination: store.textDestination,
        );
        if (!mounted) return;
        if (encrypted != null) {
          await pick(shared: true, encrypted: encrypted);
        } else {
          await audio.invokeMethod('discardShare');
        }
      }
    } catch (e) {
      if (mounted) toast(context, issue(e));
    } finally {
      sharedBusy = false;
    }
  }

  void _onRoute() {
    if (mounted) setState(() => _selected = _routes.selected);
  }

  void _select(String? id) {
    if (isBrowser) {
      _routes.select(id);
    } else {
      setState(() => _selected = id);
    }
  }

  void open(Meeting m, {bool fresh = false}) {
    if (m.status == 'recording') {
      record();
      return;
    }
    if (m.pendingReview) {
      unawaited(_review(m, automatic: false));
      return;
    }
    final automatic =
        fresh &&
        store.automaticReady &&
        !store.running &&
        !m.quiet &&
        !m.archived;
    if (isBrowser || _desktop(context)) {
      _select(m.id);
      if (automatic) unawaited(store.process(context, m, automatic: true));
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DetailPage(m, processOnOpen: automatic),
      ),
    );
  }

  Future<void> pick({bool shared = false, bool? encrypted}) async {
    if (reviewing) return;
    if (!supportsAudio) {
      toast(context, '请在 Android 或 iOS 设备上导入');
      return;
    }
    try {
      final m = await store.import(
        shared: shared,
        encrypted: encrypted ?? store.encryptAudio,
      );
      if (m != null && mounted) {
        if (ModalRoute.of(context)?.isCurrent == true) {
          open(m, fresh: true);
        } else if (store.automaticReady && !store.running) {
          unawaited(store.process(context, m, automatic: true));
        } else {
          toast(context, '导入完成，录音已保存到会议库');
        }
      }
    } catch (e) {
      if (mounted) toast(context, issue(e));
    }
  }

  Future<void> record() async {
    if (!supportsAudio) {
      toast(context, '请在 Android 或 iOS 设备上录音');
      return;
    }
    if (recorderOpen || store.busy || reviewing) return;
    recorderOpen = true;
    try {
      if (store.recording == null) {
        final encrypted = store.encryptAudio;
        if (!store.notice) {
          if (!await confirm(
            context,
            '开始前请告知参会人',
            isBrowser
                ? '请确认已取得录音授权。录音将保存在本浏览器。保持页面打开并避免锁屏或休眠，否则录音可能中断。'
                : '请确认已获同意。${encrypted ? '录音会加密保存在本机。' : '录音将以明文保存在本机应用私有目录。'}'
                      '锁屏或切换应用后仍会继续录音。${isIOS ? '来电可能中断录音，请返回应用继续。' : '允许通知可在锁屏时控制录音。'}',
            '已获同意，开始录音',
          )) {
            return;
          }
          store.notice = true;
        }
        await store.start(encrypted: encrypted);
      }
      if (!mounted || store.recording == null) return;
      final m = await Navigator.push<Meeting>(
        context,
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => const RecorderPage(),
        ),
      );
      if (mounted && m != null) await _review(m);
    } catch (e) {
      if (mounted) toast(context, issue(e));
    } finally {
      recorderOpen = false;
    }
  }

  List<Meeting> visible({bool all = false}) {
    final q = query.text.toLowerCase().trim();
    return store.meetings.where((m) {
      if (m.status == 'recording') return false;
      if (!library && !all) return !m.archived;
      if (filter == '待办事项' &&
          !(m.minutes['actions'] as List? ?? []).whereType<Map>().any(
            (item) => item['done'] != true,
          )) {
        return false;
      }
      final hasMinutes = m.minutes.isNotEmpty || m.markdown.isNotEmpty;
      if (filter == '收藏' && !m.favorite ||
          filter == '已有纪要' && !hasMinutes ||
          filter == '待处理' && (hasMinutes || m.archived) ||
          filter == '已存档' && !m.archived) {
        return false;
      }
      if (date != null && !DateUtils.isSameDay(date, m.created)) return false;
      return q.isEmpty ||
          [
            m.title,
            m.notes,
            ...m.tags,
            ...m.names.values,
            m.minutes.toString(),
            m.markdown,
          ].join(' ').toLowerCase().contains(q) ||
          m.segments.any(
            (s) =>
                s.text.toLowerCase().contains(q) ||
                s.raw.toLowerCase().contains(q),
          );
    }).toList();
  }

  void reset() {
    date = null;
    filter = '全部';
    query.clear();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final current = store.meetings
          .where(
            (m) =>
                m.id == _selected &&
                m.status != 'recording' &&
                !m.pendingReview,
          )
          .firstOrNull;
      if (isBrowser && _selected != null && current == null && !store.busy) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Router.neglect(context, _routes.dismissMissingSelection);
        });
      }
      if (_desktop(context)) return _workspace(context, current);
      if (isBrowser && current != null) {
        return DetailPage(
          current,
          key: GlobalObjectKey(current),
          onClose: () => _select(null),
        );
      }
      final data = visible();
      final n = library ? data.length : data.length.clamp(0, 5);
      return PopScope(
        canPop: !library,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            setState(() {
              library = false;
              reset();
            });
          }
        },
        child: Scaffold(
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: PageSwitch(
                  child: CustomScrollView(
                    key: ValueKey(library),
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
                        sliver: SliverList.list(
                          children: [
                            Row(
                              children: [
                                if (library)
                                  IconButton(
                                    onPressed: () => setState(() {
                                      library = false;
                                      reset();
                                    }),
                                    icon: const Icon(Icons.arrow_back_rounded),
                                    tooltip: '首页',
                                  )
                                else ...[
                                  Image.asset(
                                    'assets/branding/icon-rounded.png',
                                    width: 36,
                                    height: 36,
                                    cacheWidth: 144,
                                  ),
                                  const SizedBox(width: 10),
                                ],
                                Expanded(
                                  child: Text(
                                    library ? '会议库' : '声笺',
                                    style: const TextStyle(
                                      fontSize: 25,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1,
                                    ),
                                  ),
                                ),
                                if (!library)
                                  IconButton(
                                    tooltip: '搜索',
                                    icon: const Icon(
                                      Icons.search_rounded,
                                      size: 26,
                                    ),
                                    onPressed: () =>
                                        setState(() => library = true),
                                  ),
                                if (isBrowser)
                                  const ClientDownloadButton(compact: true),
                                IconButton(
                                  tooltip: '设置',
                                  onPressed: () => _settings(),
                                  icon: const Icon(Icons.tune_rounded),
                                ),
                              ],
                            ),
                            const SizedBox(height: 20),
                            if (!library) ...[
                              if (store.showDemoNotice) const DemoNotice(),
                              if (store.importing case final progress?)
                                ImportPanel(progress)
                              else
                                _CapturePanel(onRecord: record, onImport: pick),
                              if (supportsOfflineModels) const ModelSummary(),
                              if (store.key.isEmpty) ...[
                                const SizedBox(height: 12),
                                Card(
                                  child: ListTile(
                                    onTap: () =>
                                        Navigator.pushNamed(context, '/key'),
                                    leading: Icon(
                                      Icons.auto_awesome_outlined,
                                      color: scheme.primary,
                                    ),
                                    title: const Text(
                                      '启用智能纪要',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    subtitle: const Text(
                                      '连接阿里云百炼，自动转写并整理发言',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                    trailing: const Icon(
                                      Icons.chevron_right_rounded,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 20),
                              Row(
                                children: [
                                  const Expanded(
                                    child: Text(
                                      '最近会议',
                                      style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        setState(() => library = true),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text('全部会议'),
                                        Icon(Icons.chevron_right, size: 18),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ] else ...[
                              TextField(
                                controller: query,
                                focusNode: _searchFocus,
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  hintText: '搜索标题、发言、标签或参会人',
                                  fillColor: scheme.surface,
                                  prefixIcon: const Icon(Icons.search_rounded),
                                  suffixIcon: query.text.isEmpty
                                      ? null
                                      : IconButton(
                                          onPressed: () =>
                                              setState(query.clear),
                                          icon: const Icon(Icons.close),
                                        ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  children: [
                                    for (final f in [
                                      '全部',
                                      '收藏',
                                      '已有纪要',
                                      '待处理',
                                      '已存档',
                                    ])
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          right: 6,
                                        ),
                                        child: ChoiceChip(
                                          label: Text(f),
                                          selected: filter == f,
                                          showCheckmark: false,
                                          selectedColor: scheme.onSurface,
                                          labelStyle: Theme.of(context)
                                              .textTheme
                                              .labelLarge
                                              ?.copyWith(
                                                color: f == filter
                                                    ? scheme.surface
                                                    : scheme.onSurface,
                                              ),
                                          shape: const StadiumBorder(),
                                          onSelected: (_) =>
                                              setState(() => filter = f),
                                        ),
                                      ),
                                    ActionChip(
                                      avatar: const Icon(
                                        Icons.calendar_today_outlined,
                                        size: 16,
                                      ),
                                      label: Text(
                                        date == null
                                            ? '按日期'
                                            : '${DateFormat('MM/dd').format(date!)} ×',
                                      ),
                                      onPressed: () async {
                                        final result = date != null
                                            ? null
                                            : await showDatePicker(
                                                context: context,
                                                initialDate: DateTime.now(),
                                                firstDate: DateTime(2000),
                                                lastDate: DateTime.now(),
                                              );
                                        if (mounted) {
                                          setState(() => date = result);
                                        }
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              if (store.recording != null)
                                FilledButton.icon(
                                  onPressed: record,
                                  icon: const Icon(Icons.graphic_eq),
                                  label: const Text('返回录音'),
                                ),
                            ],
                            if (library && store.importing != null)
                              ImportPanel(store.importing!),
                            if (store.busy &&
                                store.importing == null &&
                                store.busyLabel.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  children: [
                                    Text(store.busyLabel),
                                    const SizedBox(height: 8),
                                    const LinearProgressIndicator(),
                                  ],
                                ),
                              ),
                            const SizedBox(height: 8),
                            if (n == 0 && store.importing == null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 38,
                                  horizontal: 16,
                                ),
                                child: Column(
                                  children: [
                                    Icon(
                                      library
                                          ? Icons.search_off_rounded
                                          : Icons.library_music_outlined,
                                      size: 38,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(height: 14),
                                    Text(
                                      library ? '没有符合条件的会议' : '还没有录音',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 16,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      library
                                          ? '换个关键词或筛选条件试试'
                                          : '录制或上传后，可以在这里回听和整理',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                        fontSize: 13,
                                      ),
                                    ),
                                    if (library)
                                      TextButton(
                                        onPressed: () => setState(reset),
                                        child: const Text('重置筛选'),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 32),
                        sliver: SliverList.builder(
                          itemCount: n,
                          itemBuilder: (_, i) =>
                              _MeetingTile(data[i], () => open(data[i])),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _CapturePanel extends StatelessWidget {
  const _CapturePanel({required this.onRecord, required this.onImport});
  final VoidCallback onRecord, onImport;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final dark = c.brightness == Brightness.dark;
    final active = store.recording;
    final disabled = store.busy || store.changingEncryption;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? [const Color(0xff1b3735), const Color(0xff202b29)]
              : [const Color(0xffdef4eb), const Color(0xffedf6f3)],
        ),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 16, 0),
            child: active == null
                ? AudioEncryptionToggle(
                    encrypted: store.encryptAudio,
                    onChanged: disabled
                        ? null
                        : (value) => chooseAudioEncryption(context, value),
                  )
                : Wrap(
                    spacing: 14,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${store.micState == 'paused' ? '已暂停' : '录音中'}  ${durationLabel(active.ms, full: true)}',
                        style: TextStyle(
                          color: c.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      AudioStorageLabel(encrypted: active.audioEncrypted),
                    ],
                  ),
          ),
          Image.asset(
            'assets/branding/wave.png',
            height: 108,
            width: double.infinity,
            fit: BoxFit.fill,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: dark ? c.primary : const Color(0xff102d28),
                    minimumSize: const Size(0, 56),
                  ),
                  onPressed: disabled ? null : onRecord,
                  icon: const Icon(Icons.mic_rounded, size: 24),
                  label: Text(
                    active == null ? '立即录音' : '返回录音',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                if (active == null) ...[
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: disabled
                        ? null
                        : store.running
                        ? () => toast(context, '请等待当前会议处理完成，或在会议详情暂停处理')
                        : onImport,
                    style: FilledButton.styleFrom(
                      backgroundColor: c.surface,
                      foregroundColor: c.onSurface,
                      minimumSize: const Size(0, 50),
                    ),
                    icon: const Icon(Icons.file_upload_outlined),
                    label: const Text(
                      '上传录音',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MeetingTile extends StatelessWidget {
  const _MeetingTile(this.m, this.open);
  final Meeting m;
  final VoidCallback open;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final status = m.pendingReview
        ? '待确认'
        : m.archived
        ? '已存档'
        : switch (m.status) {
            'failed' => '待继续',
            'ready' => '已整理',
            'transcribed' => '已转写 · 待生成纪要',
            'processing' => '${m.stage} · 总进度 ${(m.progress * 100).floor()}%',
            _ => '仅本地',
          };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 15, 6, 15),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 46,
                      decoration: BoxDecoration(
                        color: c.primary.withValues(alpha: .09),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: Icon(
                        m.status == 'ready'
                            ? Icons.article_outlined
                            : Icons.graphic_eq_rounded,
                        color: c.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '${DateFormat('MM/dd HH:mm').format(m.created)}  ·  ${durationLabel(m.ms)}  ·  $status',
                            style: TextStyle(
                              fontSize: 12,
                              color: c.onSurfaceVariant,
                            ),
                          ),
                          if (m.tags.isNotEmpty)
                            Text(
                              m.tags.map((s) => '#$s').join('  '),
                              style: TextStyle(color: c.primary, fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: m.favorite ? '取消收藏' : '收藏',
                      onPressed: () {
                        m.favorite = !m.favorite;
                        store.save();
                      },
                      icon: Icon(
                        m.favorite
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        color: m.favorite
                            ? const Color(0xffd99729)
                            : c.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                if (m.status == 'processing')
                  Padding(
                    padding: const EdgeInsets.fromLTRB(2, 14, 12, 0),
                    child: LinearProgressIndicator(value: m.progress),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ImportPanel extends StatelessWidget {
  const ImportPanel(this.progress, {super.key});
  final ImportProgress progress;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final value = progress.fraction;
    final status = isBrowser
        ? '请保持页面打开，关闭或刷新会中断导入。'
        : progress.background
        ? '可切换到其他应用，通知栏可查看进度。请勿强制停止声笺。'
        : '后台服务尚未启用，请保持应用在前台。';
    return Semantics(
      container: true,
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Color.alphaBlend(c.primary.withValues(alpha: .06), c.surface),
          border: Border.all(color: c.primary.withValues(alpha: .16)),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.audio_file_outlined, size: 21, color: c.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '导入录音 · 本机处理',
                    style: TextStyle(
                      color: c.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (value != null)
                  Text(
                    '${(value * 100).floor()}%',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                      color: c.primary,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              progress.title,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 19),
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              borderRadius: BorderRadius.circular(8),
              minHeight: 7,
              value: value,
              semanticsLabel: progress.title,
            ),
            const SizedBox(height: 10),
            Text(
              progress.detail,
              style: const TextStyle(
                fontSize: 13,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            if (!progress.cancelling && !progress.saving) ...[
              const SizedBox(height: 12),
              AudioStorageLabel(encrypted: progress.encrypted),
            ],
            if (progress.canCancel) ...[
              const SizedBox(height: 6),
              Text(
                '${progress.encrypted ? '导入需解码、转换格式并加密，长录音耗时更久。' : '关闭加密后仍需解码和转换格式，长录音耗时更久。'}\n'
                '$status\n${store.automaticReady ? '录音将交由百炼转写，文字发送至${store.textDestination}。' : '此步骤不会向百炼上传音频。'}',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: c.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () async {
                    try {
                      await store.cancelImport();
                    } catch (e) {
                      if (context.mounted) toast(context, issue(e));
                    }
                  },
                  icon: const Icon(Icons.close_rounded, size: 17),
                  label: const Text('取消导入'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
