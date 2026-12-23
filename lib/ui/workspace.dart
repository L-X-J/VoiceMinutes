part of '../main.dart';

extension _Workspace on _LibraryState {
  void _settings() => showWorkspaceWindow(
    context,
    WorkspaceView.settings,
    child: const SettingsPage(),
  );

  void _search() {
    _update(() => _collapsed = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchFocus.requestFocus();
        query.selection = TextSelection(
          baseOffset: 0,
          extentOffset: query.text.length,
        );
      }
    });
  }

  Future<void> _menu(Meeting meeting, Offset at) async {
    final size = Overlay.of(context).context.size!;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        at.dx,
        at.dy,
        size.width - at.dx,
        size.height - at.dy,
      ),
      items: [
        const PopupMenuItem(value: 'open', child: Text('打开会议')),
        PopupMenuItem(
          value: 'star',
          child: Text(meeting.favorite ? '取消收藏' : '收藏'),
        ),
        if (meeting.status != 'processing')
          PopupMenuItem(
            value: 'archive',
            child: Text(meeting.archived ? '移出存档' : '存档'),
          ),
      ],
    );
    if (!mounted || action == null || !store.meetings.contains(meeting)) return;
    if (action == 'open') return open(meeting);
    final favorite = meeting.favorite;
    final archived = meeting.archived;
    if (action == 'star') {
      meeting.favorite = !favorite;
    } else {
      meeting.archived = !archived;
    }
    try {
      await store.save();
    } catch (_) {
      meeting.favorite = favorite;
      meeting.archived = archived;
      if (mounted) {
        _update(() {});
        toast(context, '保存失败，请检查可用空间');
      }
    }
  }

  Future<void> _chooseDate() async {
    final result = date != null
        ? null
        : await showDatePicker(
            context: context,
            initialDate: DateTime.now(),
            firstDate: DateTime(2000),
            lastDate: DateTime.now(),
          );
    if (mounted) _update(() => date = result);
  }

  Widget _workspace(BuildContext context, Meeting? current) {
    final meetings = visible(all: true);
    final selected =
        current ??
        store.meetings
            .where(
              (m) => m.status != 'recording' && !m.pendingReview && !m.archived,
            )
            .firstOrNull;
    final cs = Theme.of(context).colorScheme;
    final wide = !_collapsed || store.importing != null;
    final width = MediaQuery.sizeOf(context).width;
    final compact =
        width * 14 / MediaQuery.textScalerOf(context).scale(14) < 900;
    final disabled = store.busy || store.changingEncryption;
    final detail = selected == null
        ? Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.graphic_eq_rounded, color: cs.primary, size: 52),
                const SizedBox(height: 20),
                Text('选择一场会议', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(
                  isBrowser ? '录制新会议，或将音频文件拖入窗口' : '录制新会议，或导入已有录音',
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              ],
            ),
          )
        : DetailPage(
            selected,
            key: isBrowser ? GlobalObjectKey(selected) : ValueKey(selected.id),
            embedded: true,
            onClose: () => _select(null),
          );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): _search,
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): _search,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: Column(
              children: [
                Material(
                  color: cs.surface,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: wide ? '收起会议库' : '展开会议库',
                          onPressed: store.importing != null
                              ? null
                              : () => _update(() => _collapsed = !_collapsed),
                          icon: Icon(
                            wide ? Icons.menu_open_rounded : Icons.menu_rounded,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Image.asset(
                          'assets/branding/icon-rounded.png',
                          width: 34,
                          height: 34,
                        ),
                        const SizedBox(width: 10),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 136),
                          child: const Text(
                            '声笺',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if (!compact) ...[
                          const SizedBox(width: 8),
                          Text(
                            'VoiceMinutes',
                            style: TextStyle(
                              color: cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (supportsOfflineModels && !wide)
                          IconButton(
                            tooltip: '每日记录',
                            onPressed: () => openJournal(context),
                            icon: const Icon(Icons.graphic_eq_rounded),
                          ),
                        if (!wide) ...[
                          IconButton(
                            tooltip: '立即录音',
                            onPressed: disabled ? null : record,
                            icon: const Icon(Icons.mic_rounded),
                          ),
                          IconButton(
                            tooltip: '导入录音',
                            onPressed:
                                disabled ||
                                    store.running ||
                                    store.recording != null
                                ? null
                                : pick,
                            icon: const Icon(Icons.file_upload_outlined),
                          ),
                        ],
                        if (compact)
                          IconButton(
                            tooltip: '搜索',
                            onPressed: _search,
                            icon: const Icon(Icons.search_rounded),
                          )
                        else
                          TextButton.icon(
                            onPressed: _search,
                            icon: const Icon(Icons.search_rounded),
                            label: const Text('搜索  ⌘ / Ctrl K'),
                          ),
                        if (isBrowser) ClientDownloadButton(compact: compact),
                        const SizedBox(width: 10),
                        IconButton(
                          tooltip: '切换主题',
                          onPressed: () async {
                            final original = store.theme;
                            store.theme = cs.brightness == Brightness.dark
                                ? ThemeMode.light
                                : ThemeMode.dark;
                            try {
                              await store.save();
                            } catch (_) {
                              store.theme = original;
                              if (context.mounted) toast(context, '无法保存主题');
                            }
                          },
                          icon: Icon(
                            cs.brightness == Brightness.dark
                                ? Icons.light_mode_outlined
                                : Icons.dark_mode_outlined,
                          ),
                        ),
                        IconButton(
                          tooltip: '设置',
                          onPressed: _settings,
                          icon: const Icon(Icons.tune_rounded),
                        ),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: SplitView(
                    label: '调整会议库宽度',
                    minLeft: wide ? 248 : 0,
                    maxLeft: wide ? 410 : 0,
                    initialLeft: 284,
                    minRight: MediaQuery.sizeOf(context).width >= 1020
                        ? 750
                        : 430,
                    left: wide
                        ? _sidebar(context, meetings, selected, disabled)
                        : const SizedBox.shrink(),
                    right: detail,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sidebar(
    BuildContext context,
    List<Meeting> meetings,
    Meeting? current,
    bool disabled,
  ) {
    final cs = Theme.of(context).colorScheme;
    return CustomScrollView(
      key: const PageStorageKey('sidebar'),
      primary: false,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 12, 12),
          sliver: SliverList.list(
            children: [
              if (store.showDemoNotice) const DemoNotice(),
              if (store.importing case final progress?)
                ImportPanel(progress)
              else ...[
                FilledButton.icon(
                  onPressed: disabled ? null : record,
                  icon: const Icon(Icons.mic_rounded, size: 20),
                  label: Text(store.recording == null ? '立即录音' : '返回录音'),
                ),
                if (store.recording == null) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      side: BorderSide(color: cs.outlineVariant),
                      backgroundColor: cs.surface,
                    ),
                    onPressed: disabled || store.running ? null : pick,
                    icon: const Icon(Icons.file_upload_outlined, size: 20),
                    label: const Text('导入录音'),
                  ),
                ],
                if (store.busy && store.busyLabel.isNotEmpty) ...[
                  Text(store.busyLabel),
                  const LinearProgressIndicator(),
                ],
              ],
              if (supportsOfflineModels) ...[
                const JournalTile(),
                const ModelSummary(),
              ],
              const SizedBox(height: 12),
              for (final (value, label, icon) in const [
                ('全部', '会议记录', Icons.history_rounded),
                ('收藏', '我的收藏', Icons.star_outline_rounded),
                ('待办事项', '待办事项', Icons.check_box_outlined),
                ('已存档', '已存档', Icons.inventory_2_outlined),
              ])
                ListTile(
                  dense: true,
                  minTileHeight: 42,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  selected: filter == value,
                  selectedTileColor: cs.primary.withValues(alpha: .09),
                  leading: Icon(icon, size: 20),
                  title: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () => _update(() => filter = value),
                ),
              const Divider(height: 28),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      focusNode: _searchFocus,
                      controller: query,
                      onChanged: (_) => _update(() {}),
                      decoration: InputDecoration(
                        fillColor: cs.surface,
                        isDense: true,
                        hintText: '搜索会议',
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        suffixIcon: query.text.isEmpty
                            ? null
                            : IconButton(
                                onPressed: () => _update(query.clear),
                                icon: const Icon(Icons.close, size: 17),
                              ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: date == null ? '按日期筛选' : '清除日期筛选',
                    onPressed: _chooseDate,
                    icon: Icon(
                      Icons.calendar_today_outlined,
                      size: 18,
                      color: date == null ? cs.onSurfaceVariant : cs.primary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                '${date == null ? "共" : DateFormat("MM/dd").format(date!)}  ${meetings.length} 场会议',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
              if (meetings.isEmpty) ...[
                const SizedBox(height: 24),
                const Center(child: Text('未找到会议')),
                TextButton(
                  onPressed: () => _update(reset),
                  child: const Text('重置筛选'),
                ),
              ],
            ],
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 8, 16),
          sliver: SliverList.builder(
            itemCount: meetings.length,
            itemBuilder: (context, i) {
              final m = meetings[i];
              final active = m == current;
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Material(
                  color: active ? cs.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => open(m),
                    onSecondaryTapDown: (e) => _menu(m, e.globalPosition),
                    onLongPress: () {
                      final box = context.findRenderObject() as RenderBox;
                      _menu(m, box.localToGlobal(box.size.center(Offset.zero)));
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (m.favorite)
                                const Icon(
                                  Icons.star_rounded,
                                  color: Color(0xffd99729),
                                  size: 16,
                                ),
                              Expanded(
                                child: Text(
                                  m.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: active ? cs.primary : cs.onSurface,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (m.archived)
                                Icon(
                                  Icons.inventory_2_outlined,
                                  size: 15,
                                  color: cs.onSurfaceVariant,
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${DateFormat("MM/dd HH:mm").format(m.created.toLocal())}    ·    ${durationLabel(m.ms)}',
                            style: TextStyle(
                              color: cs.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                          if (m.status == 'processing')
                            LinearProgressIndicator(value: m.progress),
                          if (m.status == 'failed')
                            Text(
                              '待继续',
                              style: TextStyle(color: cs.error, fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        if (isBrowser)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 4, 16, 24),
            sliver: SliverToBoxAdapter(
              child: Text(
                '资料仅保存在当前浏览器。清除站点数据或退出无痕窗口前，请先备份。',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.6,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ),
      ],
    );
  }
}
