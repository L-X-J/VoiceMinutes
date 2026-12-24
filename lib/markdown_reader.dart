import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ai/local_minutes.dart';
import 'ai/text_endpoint.dart' show ProcessingFailure;
import 'exports.dart';
import 'models.dart';
import 'store.dart';

/// Never resolve relative paths or hand custom protocols to the OS. The
/// destination in the confirmation is the same URI passed to the launcher.
Uri? markdownWebLink(String? href) {
  if (href == null || RegExp(r'[\x00-\x20\x7f\\]').hasMatch(href)) {
    return null;
  }
  final uri = Uri.tryParse(href);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

Future<void> _openLink(BuildContext context, String? href) async {
  final uri = markdownWebLink(href);
  if (uri == null) {
    toast(context, '已阻止非网页地址或无效链接');
    return;
  }
  if (!await confirm(context, '打开外部网页？', uri.toString(), '打开')) return;
  try {
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  } catch (_) {
    // Do not expose platform errors containing private URL parameters.
  }
  if (context.mounted) toast(context, '无法打开此链接');
}

/// The only rendering path for meeting documents, revisions and history.
/// HTML stays inert, image URLs never reach an image or asset provider.
class SafeMarkdown extends StatelessWidget {
  const SafeMarkdown(
    this.source, {
    super.key,
    this.scrollable = false,
    this.header,
  });

  final String source;
  final bool scrollable;
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final body = theme.textTheme.bodyLarge!.copyWith(
      color: cs.onSurface,
      height: 1.7,
      fontSize: 16,
    );
    TextStyle heading(double size) =>
        body.copyWith(height: 1.4, fontSize: size, fontWeight: FontWeight.bold);
    return SelectionArea(
      child: _DocumentBlocks(
        data: source,
        header: header,
        scrollable: scrollable,
        onTapLink: (_, href, _) => _openLink(context, href),
        imageBuilder: (_, _, alt) => Text(
          alt == null || alt.isEmpty ? '〔图片未加载〕' : '〔图片未加载 · $alt〕',
          style: theme.textTheme.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
        ),
        styleSheet: MarkdownStyleSheet(
          p: body,
          h1: heading(25),
          h2: heading(22),
          h3: heading(19),
          h4: heading(17),
          h5: heading(16),
          h6: heading(15).copyWith(color: cs.onSurfaceVariant),
          h2Padding: const EdgeInsets.only(top: 8),
          h3Padding: const EdgeInsets.only(top: 4),
          a: TextStyle(color: cs.primary, decoration: TextDecoration.underline),
          blockSpacing: 12,
          listBullet: body.copyWith(color: cs.primary),
          checkbox: body.copyWith(color: cs.primary),
          tableHead: heading(14),
          tableBody: body.copyWith(fontSize: 14),
          tableHeadCellsDecoration: BoxDecoration(
            color: cs.surfaceContainerLow,
          ),
          tableBorder: TableBorder.all(color: cs.outlineVariant),
          tableColumnWidth: const IntrinsicColumnWidth(),
          tableCellsPadding: const EdgeInsets.symmetric(
            vertical: 7,
            horizontal: 12,
          ),
          tablePadding: const EdgeInsets.only(bottom: 10),
          tableScrollbarThumbVisibility: true,
          blockquote: body.copyWith(color: cs.onSurfaceVariant),
          blockquoteDecoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            border: Border(left: BorderSide(color: cs.primary, width: 3)),
          ),
          blockquotePadding: const EdgeInsets.symmetric(
            vertical: 8,
            horizontal: 12,
          ),
          horizontalRuleDecoration: BoxDecoration(
            border: Border(top: BorderSide(color: cs.outlineVariant)),
          ),
          code: body.copyWith(
            fontFamily: 'monospace',
            fontFamilyFallback: const ['VM Sans'],
            fontSize: 14,
            backgroundColor: cs.surfaceContainerLow,
          ),
          codeblockDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: cs.surfaceContainerLow,
          ),
        ),
      ),
    );
  }
}

/// A lazy viewport for long documents and a compact form for chat previews.
/// Keeping a shared MarkdownWidget prevents renderer options from diverging.
class _DocumentBlocks extends MarkdownWidget {
  const _DocumentBlocks({
    required super.data,
    required super.styleSheet,
    required super.imageBuilder,
    required super.onTapLink,
    required this.header,
    required this.scrollable,
  }) : super(softLineBreak: true, forceStrutHeight: false);

  final Widget? header;
  final bool scrollable;

  @override
  Widget build(BuildContext context, List<Widget>? children) {
    if (!scrollable) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children!,
      );
    }
    return ListView(
      primary: false,
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
      children: [?header, ...children!],
    );
  }
}

Future<void> copyMarkdown(
  BuildContext context,
  String source, {
  required bool plain,
}) async {
  try {
    final text = plain ? markdownToPlainText(source) : source;
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) toast(context, plain ? '已复制纯文本' : '已复制 Markdown 原文');
  } catch (_) {
    if (context.mounted) toast(context, '复制失败，请检查剪贴板权限');
  }
}

Future<void> showMarkdownDocument(
  BuildContext context,
  Meeting meeting, {
  bool edit = false,
  String? version,
  LocalMinutesDraft? generated,
}) => showDialog<void>(
  context: context,
  builder: (_) => _DocumentDialog(
    meeting,
    edit: edit,
    version: version,
    generated: generated,
  ),
);

Future<void> showMarkdownHistory(BuildContext context, Meeting meeting) async {
  final snapshot = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
        children: [
          ListTile(
            title: Text(
              'Markdown 历史版本',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            subtitle: const Text('选择一个版本查看全文。恢复后，当前文档仍可在历史中找回。'),
          ),
          for (final item in meeting.markdownRevisions)
            if (item['markdown'] case final String source)
              ListTile(
                leading: const Icon(Icons.history_rounded),
                title: Text(
                  DateFormat('yyyy-MM-dd HH:mm:ss')
                      .format(DateTime.parse(item['savedAt']).toLocal()),
                ),
                subtitle: Text(
                  source.trim(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(ctx, source),
              ),
        ],
      ),
    ),
  );
  if (snapshot != null && context.mounted) {
    await showMarkdownDocument(context, meeting, version: snapshot);
  }
}

class _DocumentDialog extends StatefulWidget {
  const _DocumentDialog(
    this.meeting, {
    required this.edit,
    this.version,
    this.generated,
  });

  final Meeting meeting;
  final bool edit;
  final String? version;
  final LocalMinutesDraft? generated;

  @override
  State<_DocumentDialog> createState() => _DocumentDialogState();
}

class _DocumentDialogState extends State<_DocumentDialog> {
  late final String _original =
      widget.generated?.original ?? widget.meeting.markdown;
  late final _controller = TextEditingController(
    text: widget.generated?.markdown ?? widget.version ?? _original,
  );
  late bool _editing = widget.edit || widget.generated != null;
  late bool _preview = widget.generated != null;
  bool _confirming = false, _saving = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _requestClose() async {
    final route = ModalRoute.of(context);
    if (_saving || _confirming || route?.isCurrent != true) return;
    _confirming = true;
    final discard =
        _controller.text == _original ||
        await confirm(context, '放弃未保存的修改？', '关闭后将丢弃当前编辑的 Markdown 草稿。', '放弃修改');
    _confirming = false;
    if (mounted && discard && route?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Future<void> _save() async {
    final value = _controller.text;
    if (_saving || _confirming || value.trim().isEmpty) return;
    final paused = widget.meeting.checkpoint['markdownJob'] != null;
    if (widget.generated != null && (_original.isNotEmpty || paused)) {
      _confirming = true;
      final accepted = await confirm(
        context,
        _original.isEmpty ? '保存本机纪要？' : '替换原纪要？',
        [
          if (_original.isNotEmpty && value != _original) '原纪要会保留在历史版本中。',
          if (paused) '保存后将结束之前暂停的云端纪要任务，已发生的费用不变。',
          '逐字稿不会改变。',
        ].join(),
        _original.isEmpty ? '确认保存' : '确认替换',
      );
      _confirming = false;
      if (!accepted || !mounted) return;
    }
    if (widget.version != null &&
        !await confirm(
          context,
          '恢复此版本？',
          '仅替换当前 Markdown 纪要。当前内容会加入历史版本。',
          '确认恢复',
        )) {
      return;
    }
    if (!mounted) return;
    final meeting = widget.meeting;
    if (meeting.status == 'processing') {
      setState(() => _error = '正在生成纪要。草稿仍在，请等待任务结束。');
      return;
    }
    if (meeting.markdown != _original || !store.meetings.contains(meeting)) {
      setState(() => _error = '原文档已变更，请先复制草稿并重新打开会议。');
      return;
    }
    setState(() => _saving = true);
    try {
      await store.replaceMarkdown(meeting, value, generated: widget.generated);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error is ProcessingFailure
              ? error.message
              : '未能保存。草稿仍在，请检查本机存储后重试。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final history = widget.version != null;
    final cs = Theme.of(context).colorScheme;
    final canEdit = widget.meeting.status != 'processing';
    final body = Scaffold(
      backgroundColor: cs.surface,
      appBar: AppBar(
        backgroundColor: cs.surface,
        automaticallyImplyLeading: false,
        titleSpacing: 4,
        leading: IconButton(
          tooltip: _editing ? '取消编辑' : '关闭',
          onPressed: _saving ? null : () => Navigator.maybePop(context),
          icon: const Icon(Icons.close_rounded),
        ),
        title: Text(
          history
              ? '历史版本'
              : widget.generated != null
              ? '本机纪要草稿'
              : _editing
              ? '编辑 Markdown'
              : widget.meeting.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_editing)
            IconButton(
              tooltip: _preview
                  ? (widget.generated == null ? '返回源码' : '编辑源码')
                  : '预览草稿',
              onPressed: _saving
                  ? null
                  : () => setState(() => _preview = !_preview),
              icon: Icon(
                _preview ? Icons.code_rounded : Icons.visibility_outlined,
              ),
            ),
          if (history || _editing)
            TextButton(
              onPressed:
                  _saving ||
                      !canEdit ||
                      _controller.text.trim().isEmpty ||
                      (widget.generated == null &&
                          _controller.text == _original)
                  ? null
                  : _save,
              child: Text(history ? '恢复' : '保存'),
            )
          else if (canEdit)
            IconButton(
              tooltip: '编辑源码',
              onPressed: () => setState(() => _editing = true),
              icon: const Icon(Icons.edit_outlined),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Divider(height: 1),
            if (widget.generated != null && _preview)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Text(
                  '请对照逐字稿核对决定、负责人和期限，保存后生效。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_error!, style: TextStyle(color: cs.error)),
              ),
            Expanded(
              child: _editing && !_preview
                  ? TextField(
                      controller: _controller,
                      autofocus: true,
                      readOnly: _saving,
                      expands: true,
                      maxLines: null,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      smartDashesType: SmartDashesType.disabled,
                      smartQuotesType: SmartQuotesType.disabled,
                      textAlignVertical: TextAlignVertical.top,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontFamilyFallback: ['VM Sans'],
                        height: 1.6,
                      ),
                      decoration: const InputDecoration(
                        contentPadding: EdgeInsets.all(20),
                        filled: false,
                        hintText: '输入 Markdown 正文',
                        border: InputBorder.none,
                      ),
                      onChanged: (value) => setState(() {
                        _error = value.trim().isEmpty ? '正文不能为空' : null;
                      }),
                    )
                  : SafeMarkdown(_controller.text, scrollable: true),
            ),
          ],
        ),
      ),
    );
    return PopScope(
      // Intercept all editor exits, even a back event arriving in the
      // same frame as the first keystroke. Consult the live controller.
      canPop: !_editing && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestClose();
      },
      child: size.width < 720
          ? Dialog.fullscreen(child: body)
          : Dialog(
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 980,
                  maxHeight: size.height * .9,
                ),
                child: body,
              ),
            ),
    );
  }
}
