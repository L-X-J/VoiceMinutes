import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'exports.dart';
import 'models.dart';

Future<void> showExportPreview(
  BuildContext context,
  Meeting meeting, {
  MinuteMode mode = MinuteMode.structured,
}) async {
  await Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => _ExportOptions(meeting, mode)),
  );
}

const _formats = {
  'PDF': 'PDF 文档',
  'DOCX': 'Word 文档',
  'MD': 'Markdown 笔记',
  'TXT': '纯文本',
  'SRT': '分段字幕',
};

class _ExportOptions extends StatefulWidget {
  const _ExportOptions(this.meeting, this.mode);
  final MinuteMode mode;
  final Meeting meeting;

  @override
  State<_ExportOptions> createState() => _ExportOptionsState();
}

class _ExportOptionsState extends State<_ExportOptions> {
  late final _available = Exports.available(widget.meeting, mode: widget.mode);
  late final _markdown = _available.contains(ExportSection.markdown);
  late final _selected = _markdown ? {ExportSection.markdown} : {..._available};
  late String _format = _markdown ? 'MD' : 'PDF';
  bool _savingAudio = false;

  Future<void> _downloadAudio() async {
    if (_savingAudio) return;
    setState(() => _savingAudio = true);
    try {
      await Exports.downloadAudio(widget.meeting);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('录音导出失败，请检查录音是否完整及可用空间')));
      }
    } finally {
      if (mounted) setState(() => _savingAudio = false);
    }
  }

  bool get _subtitles => _format == 'SRT';

  void _preview() {
    try {
      final document = Exports.preview(
        widget.meeting,
        _format,
        sections: _selected,
        mode: widget.mode,
      );
      Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: (_) => _Preview(document)));
    } on FormatException catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _markdown ? '预览失败，请尝试仅导出 Markdown 原文。' : '预览失败，请检查所选内容。',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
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
      children: [
        for (final part in options)
          FilterChip(
            label: Text(
              part == ExportSection.title && _subtitles
                  ? '会议名称作文件名'
                  : part.label,
            ),
            selected: _selected.contains(part),
            onSelected: (value) => setState(() {
              if (value) {
                _selected.add(part);
              } else {
                _selected.remove(part);
              }
            }),
          ),
      ],
    );

    return Scaffold(
      appBar: AppBar(title: const Text('导出与分享')),
      body: _column(
        SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (Exports.canDownload) ...[
                _card([
                  OutlinedButton.icon(
                    onPressed: _savingAudio ? null : _downloadAudio,
                    icon: const Icon(Icons.audio_file_outlined),
                    label: Text(_savingAudio ? '正在导出录音' : '下载录音'),
                  ),
                  const SizedBox(height: 6),
                  Text('单独下载导入的原件或录音 WAV，文件不加密。', style: hint),
                ]),
                const SizedBox(height: 12),
              ],
              _card([
                Text('文件格式', style: titleStyle),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final type in _formats.keys)
                      ChoiceChip(
                        showCheckmark: false,
                        label: Text(type),
                        selected: _format == type,
                        onSelected: (_) => setState(() => _format = type),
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
                        onPressed: () => setState(() {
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
                      onPressed: () => setState(() {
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
                    Text(
                      _subtitles ? '导出字幕需要勾选逐字稿。' : '请至少勾选一项正文。',
                      style: hint,
                    ),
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
            ],
          ),
        ),
      ),
      bottomNavigationBar: _footer(
        FilledButton.icon(
          onPressed: hasBody ? _preview : null,
          icon: const Icon(Icons.visibility_outlined),
          label: const Text('预览文件'),
        ),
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

class _Preview extends StatefulWidget {
  const _Preview(this.document);
  final ExportDocument document;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  bool _busy = false;

  Future<void> _copy() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final text = widget.document.entries.map((entry) => entry.$2).join();
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('已复制导出内容')));
      }
    } catch (_) {
      if (mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('复制失败，请检查剪贴板权限')));
      }
    }
  }

  Future<void> _share(BuildContext anchor, {required bool share}) async {
    if (_busy) return;
    final box = anchor.findRenderObject() as RenderBox;
    final origin = box.localToGlobal(Offset.zero) & box.size;
    setState(() => _busy = true);
    try {
      await widget.document.share(sharePositionOrigin: origin, share: share);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('导出失败，请检查可用空间后重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('导出预览'),
          actions: [
            if (doc.type == 'MD' || doc.type == 'TXT')
              IconButton(
                tooltip: '复制导出内容',
                icon: const Icon(Icons.copy_outlined),
                onPressed: _busy ? null : _copy,
              ),
          ],
          leading: IconButton(
            tooltip: '调整导出内容',
            icon: const BackButtonIcon(),
            onPressed: _busy ? null : () => Navigator.pop(context),
          ),
        ),
        body: _column(
          ListView.builder(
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
                      if (doc.formatted)
                        Text('此处预览正文内容，样式和分页以导出文件为准。', style: muted),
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
          ),
        ),
        bottomNavigationBar: _footer(
          Builder(
            builder: (anchor) => Row(
              children: [
                if (Exports.canDownload && Exports.canShare) ...[
                  IconButton.outlined(
                    tooltip: '系统分享',
                    onPressed: _busy ? null : () => _share(anchor, share: true),
                    icon: const Icon(Icons.ios_share_rounded),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _share(anchor, share: !Exports.canDownload),
                    icon: _busy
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
                      _busy
                          ? '正在导出'
                          : Exports.canDownload
                          ? '下载文件'
                          : '导出并分享',
                    ),
                  ),
                ),
              ],
            ),
          ),
          note: '导出文件不加密，请确认内容和分享对象。',
        ),
      ),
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
