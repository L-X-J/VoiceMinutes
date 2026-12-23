import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'platforms/bridge.dart' show isBrowser;
import 'store.dart';

const _steps = [
  (title: '录下讨论，标记重点', body: '征得参会人同意后，点「立即录音」。听到重点就点「标记」，方便会后回听。也可以导入已有录音。'),
  (
    title: '把讨论整理成纪要',
    body: '在设置里连接阿里云百炼，再打开会议转写录音，生成 Markdown 纪要。点逐字稿里的时间就能回听原话。',
  ),
  (
    title: '由你决定何时上传',
    body: '录音默认加密存于本机。云端处理会将音频发给百炼，文字发给所选纪要服务，按用量计费。开启自动处理后不再逐次询问。',
  ),
];

const _browserSteps = [
  (
    title: '欢迎使用声笺',
    body: '经同意后录下会议，或拖入已有音频。\nAI 能转写发言、提炼纪要。你可以通过多轮对话修订，再导出 Word、PDF、Markdown 或 TXT。',
  ),
  (
    title: '自定义纪要内容和格式',
    body: '在「纪要设置」中写下要求，让 AI 把讨论整理成项目周报、访谈报告等 Markdown 文档。\n\n你可以直接编辑正文，也可以点逐字稿里的时间回听原话。',
  ),
  (
    title: '按需连接 AI 服务',
    body: '在「设置 → 阿里云百炼」填入 API Key，到「模型与费用」选转写和文字模型。文字服务也可选 DeepSeek 或自定义节点。\n\n云服务会接收所需音频或文字，可能收费。会议中可查「用量与费用」。不填密钥也能录音、回听和编辑。',
  ),
  (
    title: '记得备份会议',
    body: '资料只保存在当前浏览器。清除站点数据或退出无痕窗口可能丢失会议。请定期到设置中下载加密备份。\n\nAPI Key 仅保留在当前页面的内存中，刷新后需重新输入。',
  ),
];

Future<void> showBrowserWelcome(BuildContext context) => showDialog<void>(
  context: context,
  useSafeArea: false,
  barrierDismissible: false,
  barrierColor: Colors.black.withValues(alpha: .38),
  builder: (context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 720 && size.height >= 480;
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SizedBox(
        width: wide ? math.min(size.width * .92, 830) : size.width,
        height: wide ? math.min(size.height * .90, 555) : size.height,
        child: Material(
          color: colors.surface,
          elevation: wide ? 14 : 0,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(wide ? 24 : 0),
            side: wide
                ? BorderSide(color: colors.outlineVariant)
                : BorderSide.none,
          ),
          child: OnboardingPage(
            browser: true,
            onFinish: () {
              if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.pop(context);
              }
            },
          ),
        ),
      ),
    );
  },
);

/// An offline tour. Finishing it never opts the user into recording or upload.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({
    super.key,
    required this.onFinish,
    this.browser = isBrowser,
  });
  final bool browser;
  final VoidCallback onFinish;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final _controller = PageController();
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _goTo(int page) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.jumpToPage(page);
    } else {
      _controller.animateToPage(
        page,
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeInOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final short = MediaQuery.sizeOf(context).height < 650;
    final steps = widget.browser ? _browserSteps : _steps;
    final last = _page == steps.length - 1;
    final colors = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return PopScope(
      canPop: _page == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _page > 0) _goTo(_page - 1);
      },
      child: Scaffold(
        backgroundColor: widget.browser ? colors.surface : null,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: widget.browser
                    ? 830
                    : short
                    ? 760
                    : 540,
              ),
              child: Column(
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(24, short ? 0 : 12, 14, 0),
                    child: SizedBox(
                      height: 52,
                      child: Row(
                        children: [
                          Image.asset(
                            'assets/branding/icon-rounded.png',
                            width: 34,
                            cacheWidth: 136,
                            excludeFromSemantics: true,
                          ),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              '声笺',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 21,
                                letterSpacing: 1,
                              ),
                            ),
                          ),
                          if (!last)
                            TextButton(
                              onPressed: widget.onFinish,
                              child: const Text('跳过'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: PageView.builder(
                      controller: _controller,
                      onPageChanged: (value) => setState(() => _page = value),
                      itemCount: steps.length,
                      itemBuilder: (_, index) => _Step(index, widget.browser),
                    ),
                  ),
                  Semantics(
                    liveRegion: true,
                    label: '第 ${_page + 1} 页，共 ${steps.length} 页',
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < steps.length; i++)
                          AnimatedContainer(
                            duration: reduce
                                ? Duration.zero
                                : const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            width: _page == i ? 26 : 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: _page == i
                                  ? colors.primary
                                  : colors.onSurface.withValues(alpha: .18),
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      24,
                      short ? 12 : 24,
                      24,
                      short ? 8 : 20,
                    ),
                    child: Row(
                      children: [
                        if (_page > 0) ...[
                          IconButton.outlined(
                            tooltip: '上一步',
                            icon: const Icon(Icons.arrow_back_rounded),
                            onPressed: () => _goTo(_page - 1),
                            style: IconButton.styleFrom(
                              minimumSize: const Size.square(54),
                            ),
                          ),
                          const SizedBox(width: 14),
                        ],
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 54),
                              textStyle: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                            onPressed: last
                                ? widget.onFinish
                                : () => _goTo(_page + 1),
                            label: Text(last ? '开始使用' : '下一步'),
                            iconAlignment: IconAlignment.end,
                            icon: const Icon(Icons.arrow_forward_rounded),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step(this.index, this.browser);
  final int index;
  final bool browser;

  @override
  Widget build(BuildContext context) {
    final step = (browser ? _browserSteps : _steps)[index];
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, size) {
        final compact = size.maxHeight < 470;
        final horizontal = (compact || browser) && size.maxWidth >= 500;
        final picture = ExcludeSemantics(
          child: MediaQuery.withNoTextScaling(
            child: SizedBox(
              height: horizontal
                  ? size.maxHeight * .86
                  : math.min(size.maxHeight * (compact ? .32 : .55), 340),
              child: FittedBox(
                child: _Illustration(
                  browser && index == 2 ? 3 : index.clamp(0, 2),
                ),
              ),
            ),
          ),
        );
        final copy = Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 18 : 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: browser && horizontal
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              Semantics(
                header: true,
                child: Text(
                  step.title,
                  textAlign: browser && horizontal
                      ? TextAlign.start
                      : TextAlign.center,
                  style: TextStyle(
                    fontSize: compact ? 22 : 27,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .4,
                  ),
                ),
              ),
              SizedBox(height: compact ? 8 : 14),
              Text(
                step.body,
                textAlign: browser && horizontal
                    ? TextAlign.start
                    : TextAlign.center,
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: compact ? 15 : 16,
                  height: compact ? 1.55 : 1.7,
                ),
              ),
            ],
          ),
        );
        return SingleChildScrollView(
          primary: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: size.maxHeight),
            child: horizontal
                ? Row(
                    children: [
                      Expanded(flex: 2, child: picture),
                      Expanded(flex: 3, child: copy),
                    ],
                  )
                : Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      picture,
                      SizedBox(height: compact ? 12 : 22),
                      copy,
                      SizedBox(height: compact ? 16 : 28),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _Illustration extends StatelessWidget {
  const _Illustration(this.index);
  final int index;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const teal = Color(0xff12b89f);
    final accent = colors.primary;

    Widget sheet(Widget child) => Container(
      width: 212,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: colors.outlineVariant),
        boxShadow: const [
          BoxShadow(
            color: Color(0x20005449),
            blurRadius: 24,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: child,
    );

    Widget line(double width) => Container(
      width: width,
      height: 8,
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(6),
      ),
    );

    final card = switch (index) {
      0 => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.circle, size: 10, color: Color(0xffe97261)),
              SizedBox(width: 8),
              Text(
                '08:32',
                style: TextStyle(fontSize: 29, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          Image.asset('assets/branding/wave.png', height: 66, cacheWidth: 600),
          Icon(Icons.mic_rounded, size: 32, color: accent),
        ],
      ),
      1 => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.done_all_rounded, size: 22, color: accent),
              const SizedBox(width: 6),
              const Text('行动计划', style: TextStyle(fontWeight: FontWeight.bold)),
            ],
          ),
          line(164),
          line(117),
          const SizedBox(height: 16),
          const Text('周五前发出拍摄分镜', style: TextStyle(fontSize: 15)),
          const SizedBox(height: 6),
          Text('项目周报 · Markdown', style: TextStyle(color: accent)),
        ],
      ),
      3 => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.tune_rounded, size: 42, color: accent),
          const SizedBox(height: 14),
          for (final service in ['语音转写', '文字模型'])
            ListTile(
              dense: true,
              title: Text(service),
              trailing: Icon(Icons.check_circle_outline, color: accent),
            ),
        ],
      ),
      _ => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.shield_outlined, size: 44, color: accent),
          Image.asset('assets/branding/wave.png', height: 66, cacheWidth: 600),
          line(112),
          line(76),
        ],
      ),
    };
    final badge = switch (index) {
      0 => Icons.flag_rounded,
      1 => Icons.auto_awesome_rounded,
      3 => Icons.key_rounded,
      _ => Icons.lock_rounded,
    };
    return SizedBox(
      width: 340,
      height: 280,
      child: Stack(
        alignment: Alignment.center,
        children: [
          for (final radius in [139.0, 110.0])
            CircleAvatar(
              radius: radius,
              backgroundColor: teal.withValues(alpha: .085),
            ),
          Transform.rotate(
            angle: -9 * math.pi / 180,
            child: Container(
              width: 210,
              height: 186,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xff13be9f), Color(0xff005750)],
                ),
              ),
            ),
          ),
          sheet(card),
          Positioned(
            right: 40,
            bottom: 36,
            child: CircleAvatar(
              radius: 34,
              backgroundColor: colors.surface,
              child: CircleAvatar(
                radius: 30,
                backgroundColor: accent,
                child: Icon(badge, size: 30, color: colors.onPrimary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A non-modal, scrollable library notice. Keeping or postponing never opts
/// the user into deleting demos now or on a future launch.
class DemoNotice extends StatelessWidget {
  const DemoNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Future<void> keep({bool later = false}) async {
      try {
        await store.keepDemos(later: later);
      } catch (_) {
        if (context.mounted) toast(context, '未能保存选择，仍保留所有会议');
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: colors.primary.withValues(alpha: .075),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.headphones_rounded,
                    color: colors.primary,
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '内置演示会议',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: colors.primary,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 18),
                    tooltip: '稍后处理',
                    onPressed: () => keep(later: true),
                  ),
                ],
              ),
              Text(
                '这 ${store.demoIds.length} 场示例可体验逐字稿、纪要和录音回听。清除时会保留已修改的示例。',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  color: colors.onSurfaceVariant,
                ),
              ),
              Wrap(
                children: [
                  TextButton(onPressed: keep, child: const Text('保留演示会议')),
                  TextButton(
                    onPressed: store.busy
                        ? null
                        : () => confirmDemoCleanup(context),
                    child: const Text('清除演示会议'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> confirmDemoCleanup(BuildContext context) async {
  if (store.busy || store.running || store.recording != null) {
    toast(context, '请先结束录音或等待处理任务完成');
    return;
  }
  final confirmed = store.removableDemos;
  if (confirmed.isEmpty) {
    toast(context, '没有可清除的演示会议。已修改或无法核验的会议会保留。');
    return;
  }
  final protected = store.demoIds.length - confirmed.length;
  final ok = await confirm(
    context,
    '清除 ${confirmed.length} 场演示会议？',
    '将永久删除以下内置示例及其录音、逐字稿和纪要。你的录音、导入的会议、备份和设置都会保留。\n\n'
        '${confirmed.map((m) => '· ${m.title}').join('\n')}'
        '${protected > 0 ? '\n\n另有 $protected 场示例已修改或无法核验，将保留。' : ''}',
    '确认清除',
  );
  if (!ok || !context.mounted) return;
  // Keep the messenger of the current scaffold. The notice itself will be
  // removed when the library changes.
  final messenger = ScaffoldMessenger.of(context);
  try {
    await store.clearDemos(confirmed);
    if (messenger.mounted) {
      messenger.showSnackBar(
        SnackBar(content: Text('已清除 ${confirmed.length} 场演示会议')),
      );
    }
  } catch (_) {
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('未完成清除，请检查会议和浏览器存储后重试')),
      );
    }
  }
}
