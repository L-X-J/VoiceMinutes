import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

const _steps = [
  (title: '录下讨论，标记重点', body: '征得参会人同意后，点「立即录音」。听到重点就点「标记」，方便会后回听。也可以导入已有录音。'),
  (title: '把讨论整理成纪要', body: '在设置里连接阿里云百炼，再打开会议转写录音、整理决议和待办。点纪要里的时间就能回听原话。'),
  (
    title: '由你决定何时上传',
    body: '录音默认加密存于本机。云端处理会将音频发给百炼，文字发给所选纪要服务，按用量计费。开启自动处理后不再逐次询问。',
  ),
];

/// An offline tour. Finishing it never opts the user into recording or upload.
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.onFinish});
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
    final last = _page == _steps.length - 1;
    final colors = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return PopScope(
      canPop: _page == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _page > 0) _goTo(_page - 1);
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: short ? 760 : 540),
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
                      itemCount: _steps.length,
                      itemBuilder: (_, index) => _Step(index),
                    ),
                  ),
                  Semantics(
                    liveRegion: true,
                    label: '第 ${_page + 1} 页，共 ${_steps.length} 页',
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < _steps.length; i++)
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
  const _Step(this.index);
  final int index;

  @override
  Widget build(BuildContext context) {
    final step = _steps[index];
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, size) {
        final compact = size.maxHeight < 470;
        final horizontal = compact && size.maxWidth >= 500;
        final picture = ExcludeSemantics(
          child: MediaQuery.withNoTextScaling(
            child: SizedBox(
              height: horizontal
                  ? size.maxHeight * .86
                  : math.min(size.maxHeight * (compact ? .32 : .55), 340),
              child: FittedBox(child: _Illustration(index)),
            ),
          ),
        );
        final copy = Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 18 : 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                header: true,
                child: Text(
                  step.title,
                  textAlign: TextAlign.center,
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
                textAlign: TextAlign.center,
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
              const Text('会议待办', style: TextStyle(fontWeight: FontWeight.bold)),
            ],
          ),
          line(164),
          line(117),
          const SizedBox(height: 16),
          const Text('周五前发出拍摄分镜', style: TextStyle(fontSize: 15)),
          const SizedBox(height: 6),
          Text('▶  00:51', style: TextStyle(color: accent)),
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
