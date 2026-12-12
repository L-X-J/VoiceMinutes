import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'ai/bailian.dart';
import 'ai/revision_plan.dart';
import 'minute_editor.dart';
import 'model_settings.dart';
import 'models.dart';
import 'store.dart';

Future<void> showRevisionChat(BuildContext context, Meeting m) async {
  if (!store.canWriteMinutes) {
    if (await confirm(
          context,
          '先配置纪要服务',
          '可使用百炼、DeepSeek 官方或自定义兼容服务。只需要本机编辑时，可直接点纪要条目旁的铅笔。',
          '去设置',
        ) &&
        context.mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const ModelSettingsPage()),
      );
    }
    if (!store.canWriteMinutes || !context.mounted) return;
  }
  if (store.running || store.busy || m.status == 'processing') {
    toast(context, '请等待当前任务完成');
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute(builder: (_) => RevisionPage(meeting: m)),
  );
}

typedef _Turn = ({String request, RevisionResult result});

class RevisionPage extends StatefulWidget {
  const RevisionPage({super.key, required this.meeting, this.respond});
  final Meeting meeting;
  final Future<String> Function(List<Map<String, String>> messages)? respond;
  @override
  State<RevisionPage> createState() => _RevisionPageState();
}

class _RevisionPageState extends State<RevisionPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _turns = <_Turn>[];
  bool _thinking = false, _saving = false, _approved = false;
  String? _error;
  Bailian? _client;
  late final String _original;
  final _endpoint = store.textEndpoint;
  final _target = store.textDestination;
  Map<String, dynamic> get _draft =>
      _turns.isEmpty ? widget.meeting.minutes : _turns.last.result.draft;
  bool get _dirty => _turns.any((t) => t.result.previews.isNotEmpty);
  bool get _busy => _thinking || _saving;
  @override
  void initState() {
    super.initState();
    // Snapshot the version on entry, before an asynchronous response.
    _original = jsonEncode(widget.meeting.minutes);
  }

  @override
  void dispose() {
    _client?.close();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final request = _input.text.trim();
    if (request.isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    final payload = jsonEncode(revisionInput(widget.meeting, _draft, request));
    if (payload.length > 48000) {
      setState(() => _error = '纪要过长，请直接编辑条目。没有发送请求。');
      return;
    }
    if (!_approved) {
      final allowed = await confirm(
        context,
        '发送至纪要模型？',
        '$_target\n${_endpoint.model} · 思考强度 ${_endpoint.effortLabel}\n\n将发送当前纪要、修订要求和最近几轮对话。不会发送录音、逐字稿或单独的姓名表，正文可能含个人信息。每次发送都可能计费。修改仅保存在草稿中，确认后才会写入会议。',
        '同意并发送',
      );
      if (!mounted || !allowed) return;
      _approved = true;
    }
    if (store.textEndpoint.identity != _endpoint.identity) {
      setState(() => _error = '纪要服务已更改，请退出后重新打开。');
      return;
    }
    final messages = <Map<String, String>>[
      for (final turn in _turns.skip(
        _turns.length > 4 ? _turns.length - 4 : 0,
      )) ...[
        {'role': 'user', 'content': turn.request},
        {'role': 'assistant', 'content': turn.result.answer},
      ],
      {'role': 'user', 'content': payload},
    ];
    setState(() {
      _thinking = true;
      _error = null;
    });
    final client = _client;
    client?.close();
    try {
      final custom = widget.respond;
      final String answer;
      if (custom != null) {
        answer = await custom(messages);
      } else {
        final client = Bailian(
          store.externalText ? '' : store.key,
          store.externalText ? '' : store.workspace,
          textEndpoint: _endpoint,
          textKey: store.textKey,
        );
        _client = client;
        answer = await client.chatJson(
          revisionInstruction,
          messages,
          schema: revisionSchema,
          name: 'meeting_revision',
        );
      }
      if (!mounted) return;
      final result = applyRevision(widget.meeting, _draft, answer);
      setState(() {
        _turns.add((request: request, result: result));
        _input.clear();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOut,
          );
        }
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = e is ProcessingFailure
              ? e.message
              : '未完成修订，原纪要和草稿已保留。请核对用量。',
        );
      }
    } finally {
      _client?.close();
      _client = null;
      if (mounted) setState(() => _thinking = false);
    }
  }

  Future<void> _save() async {
    if (!_dirty || _busy) return;
    if (!await confirm(
          context,
          '应用修订稿？',
          '将保存上面预览的所有修改，保留原始逐字稿和录音。修改过的条目会沿用原引用，请核对内容。聊天记录不会保存。',
          '确认应用',
        ) ||
        !mounted) {
      return;
    }
    if (jsonEncode(widget.meeting.minutes) != _original ||
        widget.meeting.status == 'processing') {
      setState(() => _error = '这份纪要已在其他位置更新。为避免覆盖，请重新打开。');
      return;
    }
    setState(() => _saving = true);
    try {
      await store.replaceMinutes(widget.meeting, _draft);
      if (mounted) {
        toast(context, '已应用对话修订');
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = '无法保存，请检查本机存储后重试。';
          _saving = false;
        });
      }
    }
  }

  Widget _preview(ChangePreview change) {
    final c = Theme.of(context).colorScheme;
    final title = change.section == 'summary'
        ? '摘要'
        : minuteSections[change.section]!.$1;
    final action = change.before.isEmpty
        ? '新增'
        : change.after.isEmpty
        ? '删除'
        : '修改';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$action · $title',
            style: TextStyle(
              color: change.after.isEmpty ? c.error : c.primary,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          if (change.before.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                change.before,
                style: TextStyle(
                  color: c.onSurfaceVariant,
                  decoration: TextDecoration.lineThrough,
                ),
              ),
            ),
          if (change.after.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(change.after, style: const TextStyle(height: 1.5)),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_dirty && !_busy,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving) return;
        if (await confirm(
              context,
              '离开对话？',
              '尚未应用的修订和对话将丢失。已发送的请求仍可能计费。',
              '离开',
            ) &&
            context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('对话修订'),
          actions: [
            if (_turns.isNotEmpty)
              IconButton(
                tooltip: '撤销上轮',
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _input.text = _turns.removeLast().request;
                        _error = null;
                      }),
                icon: const Icon(Icons.undo_rounded),
              ),
            TextButton(
              onPressed: !_dirty || _busy ? null : _save,
              child: const Text('应用修订'),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  children: [
                    Text(
                      _endpoint.label,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: c.primary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      '告诉我哪条需要调整。可以连续补充要求，也能撤销上轮。修改会先显示在这里。',
                      style: TextStyle(height: 1.6),
                    ),
                    if (_turns.isEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final prompt in [
                            '把摘要精简到三句话',
                            '列出缺少负责人的待办',
                            '把第二项待办的截止时间改为',
                          ])
                            ActionChip(
                              label: Text(prompt),
                              onPressed: _busy
                                  ? null
                                  : () => _input.text = prompt,
                            ),
                        ],
                      ),
                    ],
                    for (final turn in _turns) ...[
                      Align(
                        alignment: Alignment.centerRight,
                        child: Container(
                          margin: const EdgeInsets.only(
                            top: 18,
                            bottom: 12,
                            left: 26,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: c.primaryContainer,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Text(
                            turn.request,
                            style: TextStyle(color: c.onPrimaryContainer),
                          ),
                        ),
                      ),
                      SelectableText(
                        turn.result.answer,
                        style: const TextStyle(height: 1.6),
                      ),
                      for (final p in turn.result.previews) _preview(p),
                    ],
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(_error!, style: TextStyle(color: c.error)),
                      ),
                  ],
                ),
              ),
              if (_thinking) const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 10, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        minLines: 1,
                        maxLines: 3,
                        enabled: !_busy,
                        maxLength: 1600,
                        decoration: const InputDecoration(
                          hintText: '输入修订要求…',
                          counterText: '',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: '发送',
                      onPressed: _busy ? null : _send,
                      icon: const Icon(Icons.arrow_upward_rounded),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
