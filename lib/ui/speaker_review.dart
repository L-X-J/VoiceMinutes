part of '../detail.dart';

/// Walk the list captured on entry once. Skipped turns remain pending for
/// the next visit, and newly created speakers are available immediately.
class _SpeakerReview extends StatefulWidget {
  const _SpeakerReview(this.page, this.pending);
  final _DetailState page;
  final List<Segment> pending;

  @override
  State<_SpeakerReview> createState() => _SpeakerReviewState();
}

class _SpeakerReviewState extends State<_SpeakerReview> {
  _DetailState get page => widget.page;
  _Audio get audio => page.audio;
  int _index = 0;
  Segment get _segment => widget.pending[_index];
  bool get _last => _index == widget.pending.length - 1;

  late final _speakers = page._speakers;
  late String _fresh = page._freshSpeaker(_speakers);
  String _speaker = 'unknown';
  late String _original;
  late String _text;
  bool _previewed = false;
  bool _busy = false;
  String? _error;

  bool get _textOnly => _speaker == 'unknown' && _text.trim() != _original;
  bool get _canSave =>
      _text.trim().isNotEmpty && (_textOnly || _speaker != 'unknown');

  @override
  void initState() {
    super.initState();
    _resetDraft();
  }

  void _resetDraft() {
    _original = (_segment.text.isEmpty ? _segment.raw : _segment.text).trim();
    _text = _original;
    _speaker = 'unknown';
    _previewed = false;
    _error = null;
  }

  Future<void> _advance({bool skip = false}) async {
    if (_busy || (!skip && !_canSave)) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      await audio.pause();
      if (!mounted) return;
      if (!skip) {
        if (!page.mounted || !await page._prepareTurnEdit() || !mounted) return;
        await store.updateSegment(
          page.m,
          _segment,
          speaker: _speaker,
          text: _text.trim() == _original ? null : _text.trim(),
        );
        if (!mounted || !page.mounted) return;
        if (!_last && _speaker == _fresh) {
          _speakers.add(_fresh);
          _fresh = page._freshSpeaker(_speakers);
        }
      }
      if (_last) {
        Navigator.pop(context);
      } else {
        _index++;
        _resetDraft();
      }
    } catch (_) {
      _error = '保存失败，请检查可用空间后重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _preview() {
    final cs = Theme.of(context).colorScheme;
    final start = _segment.start.clamp(0, audio.end);
    final end = _segment.end.clamp(0, audio.end);
    final available = end > start;
    // Short interjections can start and finish within the same second.
    String stamp(int ms) => end - start < 1000
        ? '${_stamp(ms)}.${(ms % 1000).toString().padLeft(3, '0')}'
        : _stamp(ms);
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final playing = _previewed && audio.playing;
        final resume = _previewed && audio.ms > start && audio.ms < end;
        final error = _previewed ? audio.clipError : null;
        String label() {
          if (!available) return '原音不可用';
          if (playing) return '暂停原音';
          if (resume) return '继续播放';
          if (_previewed && audio.ms >= end) return '重播原音';
          return '播放原音';
        }

        void toggle() {
          FocusScope.of(context).unfocus();
          if (playing) {
            unawaited(audio.pause());
          } else {
            setState(() => _previewed = true);
            unawaited(audio.listenAt(resume ? audio.ms : start, endMs: end));
          }
        }

        return ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          tileColor: cs.primary.withValues(alpha: .09),
          minTileHeight: 76,
          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
          horizontalTitleGap: 14,
          enabled: available && !_busy,
          onTap: toggle,
          textColor: cs.primary,
          iconColor: cs.primary,
          leading: SizedBox.square(
            dimension: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  playing
                      ? Icons.pause_circle_filled_rounded
                      : Icons.play_circle_fill_rounded,
                  size: 40,
                ),
                if (playing || resume)
                  CircularProgressIndicator(
                    strokeWidth: 2,
                    value: ((audio.ms - start) / (end - start)).clamp(0, 1),
                  ),
              ],
            ),
          ),
          title: Text(
            label(),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          subtitle: !available
              ? null
              : Text(
                  error ?? '${stamp(start)} – ${stamp(end)}',
                  style: TextStyle(
                    color: error == null ? cs.onSurfaceVariant : cs.error,
                    fontSize: 13,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
        );
      },
    );
  }

  void _select(String id) {
    FocusScope.of(context).unfocus();
    setState(() => _speaker = id);
  }

  Widget _choices() {
    if (_speakers.length > 4) {
      return page._speakerPicker(
        id: _speaker,
        speakers: _speakers,
        fresh: _fresh,
        onChanged: _busy ? null : _select,
      );
    }
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('选择发言人', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final id in [..._speakers, 'overlap', _fresh])
              ChoiceChip(
                selected: _speaker == id,
                showCheckmark: false,
                selectedColor: cs.primary,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                labelStyle: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: _speaker == id ? cs.onPrimary : cs.onSurface,
                ),
                label: Text(
                  id == _fresh ? '新建${page._from(id)}' : page._from(id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onSelected: _busy ? null : (v) => _select(v ? id : 'unknown'),
              ),
          ],
        ),
      ],
    );
  }

  Widget _heading() {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '确认发言人',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                if (widget.pending.length > 1)
                  Text(
                    '${_index + 1} / ${widget.pending.length}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            tooltip: '关闭',
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return SingleChildScrollView(
      key: ValueKey(_index),
      primary: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _heading(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Material(color: cs.surface, child: _preview()),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 6),
                  child: Text(
                    '校订文本',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 13,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                TextFormField(
                  initialValue: _original,
                  minLines: 2,
                  maxLines: 4,
                  style: const TextStyle(fontSize: 15, height: 1.4),
                  readOnly: _busy,
                  onTapOutside: (_) => FocusScope.of(context).unfocus(),
                  onChanged: (value) => setState(() => _text = value),
                  decoration: const InputDecoration(
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                _choices(),
                if (_error != null)
                  Text(_error!, style: TextStyle(color: cs.error)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _actions() {
    final action = _textOnly
        ? (_last ? '仅保存文字' : '保存文字并下一段')
        : (_last ? '确认并完成' : '确认并下一段');
    const style = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 20, 18),
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        spacing: 8,
        children: [
          TextButton(
            onPressed: _busy ? null : () => _advance(skip: true),
            child: Text(_last ? '暂不确认' : '跳过', style: style),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(56, 36),
              padding: EdgeInsets.symmetric(horizontal: _textOnly ? 14 : 24),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            onPressed: _busy || !_canSave ? null : _advance,
            child: Text(action, style: style),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final animation =
        ModalRoute.of(context)?.animation ?? kAlwaysCompleteAnimation;
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        insetPadding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(context).bottom,
        ),
        alignment: Alignment.topCenter,
        constraints: const BoxConstraints(maxWidth: 560),
        backgroundColor: Theme.of(context).colorScheme.surface,
        elevation: 0,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)),
        ),
        child: SizeTransition(
          alignment: Alignment.bottomCenter,
          sizeFactor: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
          child: SafeArea(
            minimum: const EdgeInsets.only(top: 9),
            bottom: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(child: _body()),
                _actions(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
