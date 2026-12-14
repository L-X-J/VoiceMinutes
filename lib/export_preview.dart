import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'exports.dart';
import 'models.dart';
import 'ui/desktop_window.dart';

Future<void> showExportPreview(
  BuildContext context,
  Meeting meeting, {
  MinuteMode mode = MinuteMode.structured,
}) => showWorkspaceWindow(
  context,
  WorkspaceView.export,
  meeting: meeting,
  mode: mode,
  child: ExportOptions(meeting, mode),
);

const _formats = {
  'PDF': 'PDF 文档',
  'DOCX': 'Word 文档',
  'MD': 'Markdown 笔记',
  'TXT': '纯文本',
  'SRT': '分段字幕',
};

class ExportOptions extends StatefulWidget {
  const ExportOptions(this.meeting, this.mode, {super.key});
  final MinuteMode mode;
  final Meeting meeting;

  @override
  State<ExportOptions> createState() => _ExportOptionsState();
}

class _ExportOptionsState extends State<ExportOptions> {
  late final _available = Exports.available(widget.meeting, mode: widget.mode);
  late final _markdown = _available.contains(ExportSection.markdown);
  late final _selected = _markdown ? {ExportSection.markdown} : {..._available};
  late String _format = _markdown ? 'MD' : 'PDF';
  final _scaffold = GlobalKey<ScaffoldState>();
  bool _phonePreview = false;
  Timer? _downloadCooldown;

  @override
  void dispose() {
    _downloadCooldown?.cancel();
    super.dispose();
  }

  // A browser download can complete in a single event-loop turn. Ignore the
  // second activation of a double click without blocking closing the window.
  void _preventDoubleClick() {
    if (!mounted) return;
    _downloadCooldown = Timer(const Duration(milliseconds: 550), () {
      setState(() => _downloadCooldown = null);
    });
  }

  bool _savingAudio = false, _savingFile = false;
  bool get _busy => _savingAudio || _savingFile;
  bool get _subtitles => _format == 'SRT';
  ExportDocument? _document;
  String? _previewError;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  // Export exactly what was previewed, even if a background task updates
  // the meeting. Only a change to the user's export choices takes a new snapshot.
  void _refresh() {
    _document = null;
    _previewError = null;
    if (!_selected.any(
      (s) => _subtitles ? s == ExportSection.transcript : s.isContent,
    )) {
      return;
    }
    try {
      _document = Exports.preview(
        widget.meeting,
        _format,
        sections: _selected,
        mode: widget.mode,
      );
    } on FormatException catch (error) {
      _previewError = error.message;
    } catch (_) {
      _previewError = _markdown ? '预览失败，请尝试仅导出 Markdown 原文。' : '预览失败，请检查所选内容。';
    }
  }

  void _change(VoidCallback update) {
    if (_busy) return;
    setState(() {
      update();
      _refresh();
    });
  }

  Future<bool> _canLeave() async {
    if (_busy) return false;
    if (_phonePreview && !DesktopWindow.isWide(context)) {
      setState(() => _phonePreview = false);
      return false;
    }
    return true;
  }

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(_scaffold.currentContext!)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _downloadAudio() async {
    if (_busy || _downloadCooldown != null) return;
    setState(() => _savingAudio = true);
    try {
      await Exports.downloadAudio(widget.meeting);
      _preventDoubleClick();
    } catch (_) {
      _notice('录音导出失败，请检查录音是否完整及可用空间');
    } finally {
      if (mounted) setState(() => _savingAudio = false);
    }
  }

  Future<void> _copy() async {
    try {
      final text = _document!.entries.map((entry) => entry.$2).join();
      await Clipboard.setData(ClipboardData(text: text));
      _notice('已复制导出内容');
    } catch (_) {
      _notice('复制失败，请检查剪贴板权限');
    }
  }

  Future<void> _share(BuildContext anchor, {required bool share}) async {
    final doc = _document;
    if (_busy || _downloadCooldown != null || doc == null) return;
    final box = anchor.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero) & box.size;
    setState(() => _savingFile = true);
    try {
      await doc.share(sharePositionOrigin: origin, share: share);
      _preventDoubleClick();
    } catch (_) {
      _notice('导出失败，请检查可用空间后重试');
    } finally {
      if (mounted) setState(() => _savingFile = false);
    }
  }

  Widget _copyButton() => IconButton(
    tooltip: '复制导出内容',
    icon: const Icon(Icons.copy_outlined),
    onPressed: _busy ? null : _copy,
  );

  Widget _actions(bool wide) {
    const note = '导出文件不加密，请确认内容和分享对象。';
    final enabled = !_busy && _downloadCooldown == null && _document != null;
    final buttons = Builder(
      builder: (anchor) {
        final submit = FilledButton.icon(
          onPressed: !enabled
              ? null
              : () => _share(anchor, share: !Exports.canDownload),
          icon: _savingFile
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  Exports.canDownload
                      ? Icons.download_rounded
                      : Icons.ios_share_rounded,
                ),
          label: Text(
            _savingFile
                ? '正在导出'
                : Exports.canDownload
                ? '下载文件'
                : '导出并分享',
          ),
        );
        return Row(
          children: [
            if (wide) ...[
              const Expanded(child: Text(note, style: TextStyle(fontSize: 13))),
              TextButton(
                onPressed: _busy ? null : () => Navigator.maybePop(context),
                child: const Text('取消'),
              ),
              const SizedBox(width: 12),
            ],
            if (Exports.canDownload && Exports.canShare) ...[
              IconButton.outlined(
                tooltip: '系统分享',
                onPressed: !enabled ? null : () => _share(anchor, share: true),
                icon: const Icon(Icons.ios_share_rounded),
              ),
              const SizedBox(width: 12),
            ],
            if (wide) submit else Expanded(child: submit),
          ],
        );
      },
    );
    if (!wide) return _footer(buttons, note: note);
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        child: buttons,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = DesktopWindow.isWide(context);
    final doc = _document;
    final preview = _phonePreview && doc != null;
    final canCopy = doc != null && !doc.formatted;
    final options = ExcludeFocus(
      excluding: _busy,
      child: AbsorbPointer(absorbing: _busy, child: _options(context)),
    );
    final document = doc == null
        ? Center(child: Text(_previewError ?? '请勾选要导出的正文'))
        : _DocumentPreview(doc);
    return DesktopWindow(
      view: WorkspaceView.export,
      canLeave: _canLeave,
      child: Scaffold(
        key: _scaffold,
        appBar: wide
            ? null
            : AppBar(
                title: Text(preview ? '导出预览' : '导出与分享'),
                leading: IconButton(
                  tooltip: preview
                      ? '调整导出内容'
                      : MaterialLocalizations.of(context).backButtonTooltip,
                  icon: const BackButtonIcon(),
                  onPressed: _busy ? null : () => Navigator.maybePop(context),
                ),
                actions: [if (preview && canCopy) _copyButton()],
              ),
        body: wide
            ? LayoutBuilder(
                builder: (context, constraints) => Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: (constraints.maxWidth * .36).clamp(320, 400),
                      child: options,
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(18, 6, 14, 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '文档预览',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(fontWeight: FontWeight.bold),
                                  ),
                                ),
                                if (canCopy)
                                  _copyButton()
                                else
                                  const SizedBox(height: 48),
                              ],
                            ),
                          ),
                          Expanded(child: document),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            : _column(preview ? document : options),
        bottomNavigationBar: wide || preview
            ? _actions(wide)
            : _footer(
                FilledButton.icon(
                  onPressed: _busy || doc == null
                      ? null
                      : () => setState(() => _phonePreview = true),
                  icon: const Icon(Icons.visibility_outlined),
                  label: const Text('预览文件'),
                ),
                note: _previewError,
              ),
      ),
    );
  }

  Widget _options(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final visible = ExportSection.values.where(
      (part) =>
          _available.contains(part) &&
          (!_subtitles ||
              const {
                ExportSection.transcript,
                ExportSection.title,
                ExportSection.speakers,
              }.contains(part)),
    );
    final body = visible.where((part) => part.isContent);
    final details = visible.where((part) => !part.isContent);
    final hasBody = body.any(_selected.contains);
    final all = visible.every(_selected.contains);
    final titleStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.bold,
    );

    Widget choices(Iterable<ExportSection> options) => Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final part in options)
          FilterChip(
            label: Text(
              part == ExportSection.title && _subtitles
                  ? '会议名称作文件名'
                  : part.label,
            ),
            selected: _selected.contains(part),
            onSelected: (value) => _change(() {
              if (value) {
                _selected.add(part);
              } else {
                _selected.remove(part);
              }
            }),
          ),
      ],
    );

    return SingleChildScrollView(
      key: const PageStorageKey('export-options'),
      primary: false,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _card([
            Text('文件格式', style: titleStyle),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final type in _formats.keys)
                  ChoiceChip(
                    labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                    showCheckmark: false,
                    label: Text(type),
                    selected: _format == type,
                    onSelected: (_) => _change(() => _format = type),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _subtitles ? '分段字幕只包含逐字稿和起止时间，可附发言人姓名。' : _formats[_format]!,
              style: hint,
            ),
          ]),
          const SizedBox(height: 12),
          _card([
            Row(
              children: [
                Expanded(child: Text('导出内容', style: titleStyle)),
                if (body.isNotEmpty)
                  TextButton(
                    onPressed: () => _change(() {
                      if (all) {
                        _selected.removeAll(visible.toSet());
                      } else {
                        _selected.addAll(visible);
                      }
                    }),
                    child: Text(all ? '全部取消' : '全选'),
                  ),
              ],
            ),
            if (body.isEmpty)
              Text(
                _subtitles ? '暂无可导出的字幕，请先完成转写。' : '请先添加纪要或完成转写。',
                style: hint,
              )
            else ...[
              if (_markdown && !_subtitles) ...[
                TextButton.icon(
                  icon: const Icon(Icons.description_outlined),
                  onPressed: () => _change(() {
                    _selected
                      ..clear()
                      ..add(ExportSection.markdown);
                  }),
                  label: const Text('仅导出 Markdown 正文'),
                ),
                Text(
                  _format == 'MD'
                      ? '正文原样保留链接、图片地址和 HTML。请在可信的阅读器中打开。'
                      : '保留链接文字和图片说明，不加载外部资源。',
                  style: hint,
                ),
              ] else
                Text('仅导出勾选的内容，原会议中的所有内容都会保留。', style: hint),
              const SizedBox(height: 10),
              choices(body),
              if (details.isNotEmpty) ...[
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Divider(),
                ),
                Text('附加信息', style: theme.textTheme.labelLarge),
                const SizedBox(height: 6),
                choices(details),
              ],
              if (!hasBody)
                Text(_subtitles ? '导出字幕需要勾选逐字稿。' : '请至少勾选一项正文。', style: hint),
              if (details.contains(ExportSection.speakers) &&
                  !_selected.contains(ExportSection.speakers))
                Text(
                  _markdown
                      ? '正文中提到的姓名仍会保留，请在预览中核对。'
                      : '已隐藏姓名标签和负责人。正文中提到的姓名仍会保留，请在预览中核对。',
                  style: hint,
                ),
            ],
          ]),
          if (Exports.canDownload) ...[
            const SizedBox(height: 12),
            _card([
              OutlinedButton.icon(
                onPressed: _busy || _downloadCooldown != null
                    ? null
                    : _downloadAudio,
                icon: const Icon(Icons.audio_file_outlined),
                label: Text(_savingAudio ? '正在导出录音' : '下载录音'),
              ),
              const SizedBox(height: 6),
              Text('单独下载导入的原件或录音 WAV，文件不加密。', style: hint),
            ]),
          ],
        ],
      ),
    );
  }

  Widget _card(List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    ),
  );
}

Widget _column(Widget child) => SafeArea(
  top: false,
  bottom: false,
  child: Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: child,
    ),
  ),
);

Widget _footer(Widget button, {String? note}) => SafeArea(
  top: false,
  minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
  child: Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (note != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            note,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13),
          ),
        ),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 688),
        child: SizedBox(width: double.infinity, child: button),
      ),
    ],
  ),
);

class _DocumentPreview extends StatelessWidget {
  const _DocumentPreview(this.doc);
  final ExportDocument doc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return ListView.builder(
      primary: false,
      key: const PageStorageKey('export-document'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      itemCount: doc.entries.length + 1,
      itemBuilder: (_, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(doc.filename, style: theme.textTheme.labelLarge),
                if (doc.formatted) Text('此处预览正文内容，样式和分页以导出文件为准。', style: muted),
              ],
            ),
          );
        }
        final (kind, value) = doc.entries[i - 1];
        final style = switch (kind) {
          ExportStyle.title => theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
          ExportStyle.meta => muted,
          ExportStyle.heading => theme.textTheme.titleMedium?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.bold,
          ),
          ExportStyle.speaker => theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.primary,
          ),
          ExportStyle.quote => theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontStyle: FontStyle.italic,
          ),
          ExportStyle.code => theme.textTheme.bodyMedium?.copyWith(
            fontFamily: 'monospace',
            fontFamilyFallback: const ['VM Sans'],
          ),
          _ => theme.textTheme.bodyMedium?.copyWith(height: 1.6),
        };
        // Each text block occupies its own row, so remove only the final
        // line ending. MD spacing and SRT cue separators stay visible.
        final block = doc.formatted
            ? value
            : value.replaceFirst(RegExp(r'\r?\n$'), '');
        final first = i == 1;
        final last = i == doc.entries.length;
        return Container(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(first ? 16 : 0),
              bottom: Radius.circular(last ? 16 : 0),
            ),
          ),
          padding: EdgeInsets.fromLTRB(
            18,
            first
                ? 18
                : kind == ExportStyle.heading
                ? 12
                : 0,
            18,
            last
                ? 18
                : doc.formatted
                ? 6
                : 0,
          ),
          child: kind == ExportStyle.table
              ? _TablePreview(doc.tableAt(i - 1))
              : Text(block, style: style),
        );
      },
    );
  }
}

class _TablePreview extends StatelessWidget {
  const _TablePreview(this.rows);
  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Table(
        defaultColumnWidth: const FixedColumnWidth(160),
        border: TableBorder.all(color: colors.outlineVariant),
        children: [
          for (final (index, row) in rows.indexed)
            TableRow(
              decoration: index == 0
                  ? BoxDecoration(color: colors.surfaceContainer)
                  : null,
              children: [
                for (final cell in row)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      cell,
                      style: index == 0
                          ? const TextStyle(fontWeight: FontWeight.bold)
                          : null,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
