import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import 'models.dart';
import 'store.dart';

const minuteSections = {
  'decisions': ('已确认决议', Icons.task_alt_rounded),
  'actions': ('待办事项', Icons.checklist_rounded),
  'uncertainties': ('待确认', Icons.help_outline_rounded),
  'proposals': ('讨论与提议', Icons.lightbulb_outline_rounded),
  'speakerSummaries': ('个人发言', Icons.forum_outlined),
};

/// Copy only the affected list. The original row and its citations must still
/// be available if writing the encrypted record fails.
Future<void> saveMinuteEntry(
  Meeting m,
  String section,
  Map? original,
  Map<String, dynamic>? replacement,
) {
  final next = {...m.minutes};
  final entries = List.of(next[section] as List? ?? const []);
  if (original == null) {
    entries.add(replacement!);
  } else {
    final index = entries.indexOf(original);
    if (replacement == null) {
      entries.removeAt(index);
    } else {
      entries[index] = replacement;
    }
  }
  next[section] = entries;
  return _saveMinutes(m, next);
}

Future<void> _saveMinutes(Meeting m, Map<String, dynamic> next) {
  // The library distinguishes meetings with and without minutes by isEmpty.
  if (next.entries.every((entry) {
    final value = entry.value;
    return entry.key == 'summary' && (value == null || value == '') ||
        minuteSections.containsKey(entry.key) && value is List && value.isEmpty;
  })) {
    next.clear();
  }
  return store.replaceMinutes(m, next);
}

Future<void> showMinuteEditor(
  BuildContext context,
  Meeting meeting,
  String section, {
  Map? entry,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => _MinuteEditor(meeting, section, entry),
  ),
);

class _MinuteEditor extends StatefulWidget {
  const _MinuteEditor(this.meeting, this.section, this.entry);
  final Meeting meeting;
  final String section;
  final Map? entry;

  @override
  State<_MinuteEditor> createState() => _MinuteEditorState();
}

class _MinuteEditorState extends State<_MinuteEditor> {
  Meeting get _meeting => widget.meeting;
  bool get _summary => widget.section == 'summary';
  bool get _action => widget.section == 'actions';
  bool get _hasOwner => _action || widget.section == 'speakerSummaries';
  String get _label => _summary ? '摘要' : minuteSections[widget.section]!.$1;
  late final _original = _summary
      ? _meeting.minutes['summary']?.toString() ?? ''
      : widget.entry?['text']?.toString() ?? '';
  late final _editing = _summary ? _original.isNotEmpty : widget.entry != null;
  late String _text = _original;
  late String _due = widget.entry?['dueText']?.toString() ?? '';
  late String _name = widget.entry?['ownerName']?.toString() ?? '';
  late String _owner = widget.entry?['ownerId']?.toString() ?? '';
  late final _speakers = {
    for (final s in _meeting.segments)
      if (s.speaker.isNotEmpty &&
          !const {'unknown', 'overlap'}.contains(s.speaker))
        s.speaker,
    if (_owner.isNotEmpty) _owner,
  };
  late bool _manualName =
      _speakers.isEmpty || (_owner.isEmpty && _name.isNotEmpty);
  late final _sources = {for (final s in _meeting.segments) s.id: s};
  late List<String> _refs = List<String>.from(
    widget.entry?['evidenceSegmentIds'] ?? const [],
  );
  bool _saving = false;
  String? _error;

  Map<String, dynamic> _row() {
    final row = <String, dynamic>{
      ...?widget.entry?.cast<String, dynamic>(),
      'text': _text.trim(),
      'evidenceSegmentIds': _refs,
    };
    if (_hasOwner) {
      row['ownerId'] = _manualName || _owner.isEmpty ? null : _owner;
      if (_manualName && _name.trim().isNotEmpty) {
        row['ownerName'] = _name.trim();
      } else {
        row.remove('ownerName');
      }
    }
    if (_action) {
      row['dueText'] = _due.trim();
      row['done'] ??= false;
    }
    return row;
  }

  Future<void> _save({bool delete = false}) async {
    if (_saving || !delete && _text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_summary) {
        await _saveMinutes(_meeting, {
          ..._meeting.minutes,
          'summary': delete ? '' : _text.trim(),
        });
      } else {
        await saveMinuteEntry(
          _meeting,
          widget.section,
          widget.entry,
          delete ? null : _row(),
        );
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '未能保存，原纪要仍保留。请检查可用空间后重试。';
      });
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(_summary ? '删除会议摘要？' : '删除这条纪要？'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_original, maxLines: 3, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 12),
            const Text('录音和逐字稿会保留。最近 10 个纪要版本可在编辑页恢复。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _save(delete: true);
  }

  Future<void> _history() async {
    final original = _meeting.minutes;
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('纪要历史版本'),
        content: SizedBox(
          width: 540,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final item in _meeting.revisions)
                if (item['minutes'] case final Map<String, dynamic> snapshot)
                  ExpansionTile(
                    title: Text(
                      DateFormat('yyyy-MM-dd HH:mm:ss')
                          .format(DateTime.parse(item['savedAt']).toLocal()),
                    ),
                    subtitle: Text(
                      snapshot['summary'] ?? '无摘要',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    children: [
                      if (snapshot['summary'] case final String text)
                        SelectableText(text),
                      for (final group in minuteSections.entries)
                        for (final entry in snapshot[group.key] ?? const [])
                          ListTile(
                            title: Text(group.value.$1),
                            subtitle: SelectableText(entry['text'] ?? ''),
                          ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, snapshot),
                        child: const Text('恢复整份纪要'),
                      ),
                    ],
                  ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (selected == null ||
        !mounted ||
        !await confirm(
          context,
          '恢复此版本？',
          '这会替换整份纪要及待办完成状态，放弃当前编辑草稿。录音和逐字稿不受影响。',
          '确认恢复',
        ) ||
        !mounted) {
      return;
    }
    if (!identical(original, _meeting.minutes)) {
      toast(context, '纪要已变更，请重新打开');
      return;
    }
    setState(() => _saving = true);
    try {
      await store.replaceMinutes(_meeting, selected);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '恢复失败，请检查本地存储。';
        });
      }
    }
  }

  Future<void> _pickSources() async {
    FocusScope.of(context).unfocus();
    final ids = await Navigator.push<List<String>>(
      context,
      MaterialPageRoute(builder: (_) => _SourcePicker(_meeting, _refs)),
    );
    if (ids != null && mounted) setState(() => _refs = ids);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          leadingWidth: 76,
          leading: TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          title: Text(
            '${_editing ? '编辑' : '添加'}$_label',
            style: const TextStyle(fontSize: 18),
          ),
          actions: [
            if (!_saving && _meeting.revisions.isNotEmpty)
              IconButton(
                tooltip: '历史版本',
                onPressed: _history,
                icon: const Icon(Icons.history_rounded),
              ),
            if (_saving)
              const Padding(
                padding: EdgeInsets.all(16),
                child: SizedBox.square(
                  dimension: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              TextButton(
                onPressed: _text.trim().isEmpty ? null : _save,
                child: const Text('保存'),
              ),
          ],
        ),
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: _saving,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  children: [
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 8,
                        ),
                        child: Text(_error!, style: TextStyle(color: cs.error)),
                      ),
                    Expanded(child: _fields(cs)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fields(ColorScheme cs) {
    final ownerLabel = _action ? '负责人' : '发言人';
    return ListView(
      padding: const EdgeInsets.all(20),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        TextFormField(
          initialValue: _text,
          autofocus: !_editing,
          minLines: _summary ? 7 : 4,
          maxLines: null,
          decoration: InputDecoration(
            labelText: _summary ? '会议摘要' : '内容',
            alignLabelWithHint: true,
            border: const OutlineInputBorder(),
          ),
          onChanged: (s) => setState(() => _text = s),
        ),
        if (_hasOwner) ...[
          if (_speakers.isNotEmpty) ...[
            const SizedBox(height: 18),
            DropdownButtonFormField<String>(
              initialValue: _manualName ? null : _owner,
              isExpanded: true,
              decoration: InputDecoration(labelText: ownerLabel),
              items: [
                for (final id in {'', ..._speakers})
                  DropdownMenuItem(
                    value: id,
                    child: Text(
                      _meeting.display(id),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                const DropdownMenuItem(child: Text('手动填写姓名')),
              ],
              onChanged: (id) => setState(() {
                _manualName = id == null;
                _owner = id ?? '';
              }),
            ),
          ],
          if (_manualName) ...[
            const SizedBox(height: 18),
            TextFormField(
              key: const ValueKey('ownerName'),
              initialValue: _name,
              decoration: InputDecoration(labelText: '$ownerLabel姓名（可选）'),
              onChanged: (s) => _name = s,
            ),
          ],
        ],
        if (_action) ...[
          const SizedBox(height: 18),
          TextFormField(
            key: const ValueKey('dueText'),
            initialValue: _due,
            decoration: const InputDecoration(
              labelText: '截止时间',
              hintText: '如周五下班前（可选）',
            ),
            onChanged: (s) => _due = s,
          ),
        ],
        if (!_summary && (_sources.isNotEmpty || _refs.isNotEmpty)) ...[
          const SizedBox(height: 14),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.format_quote_rounded),
            title: const Text('引用逐字稿'),
            subtitle: Text(_refs.isEmpty ? '可选，留空时不关联录音片段' : '修改正文后，请核对引用片段。'),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: _pickSources,
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final id in _refs)
                InputChip(
                  label: Text(switch (_sources[id]) {
                    final s? =>
                      '${durationLabel(s.start)} · ${_meeting.display(s.speaker)}',
                    null => '原引用不可用',
                  }, overflow: TextOverflow.ellipsis),
                  onDeleted: () => setState(() => _refs.remove(id)),
                ),
            ],
          ),
        ],
        if (_editing) ...[
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _delete,
              style: TextButton.styleFrom(foregroundColor: cs.error),
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text(_summary ? '删除摘要' : '删除条目'),
            ),
          ),
        ],
      ],
    );
  }
}

class _SourcePicker extends StatefulWidget {
  const _SourcePicker(this.meeting, this.selected);
  final Meeting meeting;
  final List<String> selected;

  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  late final _ids = widget.selected.toSet();
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final m = widget.meeting;
    final segments = _query.isEmpty
        ? m.segments
        : m.segments.where((s) {
            final text = s.text.isEmpty ? s.raw : s.text;
            return text.toLowerCase().contains(_query) ||
                m.display(s.speaker).toLowerCase().contains(_query) ||
                durationLabel(s.start).contains(_query);
          }).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('引用逐字稿'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, _ids.toList()),
            child: const Text('确定'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: TextField(
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded),
                      hintText: '搜索内容、发言人或时间',
                      suffixText: '已选 ${_ids.length}',
                    ),
                    onChanged: (s) =>
                        setState(() => _query = s.trim().toLowerCase()),
                  ),
                ),
                Expanded(
                  child: segments.isEmpty
                      ? const Center(child: Text('没有匹配的发言'))
                      : ListView.builder(
                          key: ValueKey(_query),
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          itemCount: segments.length,
                          itemBuilder: (_, i) {
                            final s = segments[i];
                            return CheckboxListTile(
                              value: _ids.contains(s.id),
                              title: Text(s.text.isEmpty ? s.raw : s.text),
                              subtitle: Text(
                                '${durationLabel(s.start)} · ${m.display(s.speaker)}',
                              ),
                              onChanged: (checked) => setState(() {
                                if (checked == true) {
                                  _ids.add(s.id);
                                } else {
                                  _ids.remove(s.id);
                                }
                              }),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
