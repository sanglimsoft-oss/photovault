import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photovault_core/photovault_core.dart';
import 'package:sanglimsoft_design/sanglimsoft_design.dart';

import '../../core/app_info.dart';
import '../../core/tr.dart';
import '../../data/session.dart';
import '../settings/settings_page.dart';
import '../viewer/viewer_page.dart';
import 'actions.dart';
import 'dialogs.dart';
import 'thumbnail.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  String? _folder;
  String? _query;
  var _sort = SortBy.newest;
  final _selected = <String>{};

  Session get _session => ref.read(sessionProvider.notifier);

  Future<void> _add() async {
    final delete = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.add_photo_alternate_outlined),
                title: Text(c.tr('Add and keep originals', '원본을 남기고 가져오기')),
                onTap: () => Navigator.pop(c, false),
              ),
              ListTile(
                leading: const Icon(Icons.drive_file_move_outline),
                title: Text(c.tr('Add, then delete originals', '가져온 뒤 원본 삭제')),
                subtitle: Text(
                  c.tr(
                    'Only copies that were checked. Your device asks you to '
                        'confirm. Some originals may stay.',
                    '대조를 마친 것만 지웁니다. 기기의 확인 창이 뜨며, 일부 원본은 '
                        '남을 수 있습니다.',
                  ),
                ),
                onTap: () => Navigator.pop(c, true),
              ),
            ],
          ),
        ),
      ),
    );
    if (delete == null || !mounted) return;
    await importMedia(context, ref, _folder, deleteOriginals: delete);
  }

  Future<void> _newFolder(Vault vault) async {
    final name = await askText(context, context.tr('New folder', '새 폴더'));
    if (name == null) return;
    final folder = await vault.createFolder(name);
    setState(() => _folder = folder.id);
    _session.changed();
  }

  Future<void> _editFolder(Vault vault, VaultFolder folder) async {
    final rename = await showModalBottomSheet<bool>(
      context: context,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            children: [
              ListTile(
                title: Text(c.tr('Rename folder', '폴더 이름 바꾸기')),
                onTap: () => Navigator.pop(c, true),
              ),
              ListTile(
                title: Text(c.tr('Remove folder', '폴더 없애기')),
                subtitle: Text(c.tr('Its items stay.', '안의 항목은 남습니다.')),
                onTap: () => Navigator.pop(c, false),
              ),
            ],
          ),
        ),
      ),
    );
    if (rename == null || !mounted) return;
    if (rename) {
      final name = await askText(
        context,
        context.tr('Rename folder', '폴더 이름 바꾸기'),
        initial: folder.name,
      );
      if (name == null) return;
      await vault.renameFolder(folder.id, name);
    } else {
      await vault.deleteFolder(folder.id);
      setState(() => _folder = null);
    }
    _session.changed();
  }

  Future<void> _move(Vault vault) async {
    final target = await showDialog<(String?,)>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(c.tr('Move to', '옮길 곳')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, (null,)),
            child: Text(c.tr('No folder', '폴더 없음')),
          ),
          for (final f in vault.folders)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, (f.id,)),
              child: Text(f.name),
            ),
        ],
      ),
    );
    if (target == null) return;
    await vault.move(_selected, target.$1);
    setState(_selected.clear);
    _session.changed();
  }

  void _toggle(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  @override
  Widget build(BuildContext context) {
    final vault = ref.watch(sessionProvider).vault;
    if (vault == null) return const Scaffold();
    final items = vault.items(
      folder: _folder,
      query: _query ?? '',
      sort: _sort,
    );
    final ids = [for (final i in items) i.id];
    _selected.removeWhere((id) => vault.item(id) == null);
    final selecting = _selected.isNotEmpty;
    final scheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: !selecting && _query == null,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        setState(() {
          _selected.clear();
          _query = null;
        });
      },
      child: Scaffold(
        appBar: selecting
            ? AppBar(
                leading: CloseButton(
                  onPressed: () => setState(_selected.clear),
                ),
                title: Text('${_selected.length}'),
                actions: [
                  IconButton(
                    tooltip: context.tr('Select all', '모두 선택'),
                    icon: const Icon(Icons.select_all),
                    onPressed: () => setState(() => _selected.addAll(ids)),
                  ),
                  IconButton(
                    tooltip: context.tr('Move', '옮기기'),
                    icon: const Icon(Icons.folder_outlined),
                    onPressed: () => _move(vault),
                  ),
                  Builder(
                    builder: (c) => IconButton(
                      tooltip: context.tr('Share', '공유'),
                      icon: const Icon(Icons.share_outlined),
                      onPressed: () => shareItems(c, ref, _selected.toList()),
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('Export', '내보내기'),
                    icon: const Icon(Icons.save_alt),
                    onPressed: () =>
                        saveItems(context, ref, _selected.toList()),
                  ),
                  IconButton(
                    tooltip: context.tr('Delete', '삭제'),
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () =>
                        deleteItems(context, ref, _selected.toList()),
                  ),
                ],
              )
            : AppBar(
                title: _query == null
                    ? Text(context.tr(AppInfo.nameEn, AppInfo.nameKo))
                    : TextField(
                        autofocus: true,
                        decoration: InputDecoration(
                          hintText: context.tr(
                            'Name or date (2026-01-31)',
                            '이름 또는 날짜(2026-01-31)',
                          ),
                        ),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                actions: [
                  IconButton(
                    tooltip: context.tr('Search', '검색'),
                    icon: Icon(_query == null ? Icons.search : Icons.close),
                    onPressed: () =>
                        setState(() => _query = _query == null ? '' : null),
                  ),
                  PopupMenuButton<SortBy>(
                    tooltip: context.tr('Sort', '정렬'),
                    icon: const Icon(Icons.sort),
                    initialValue: _sort,
                    onSelected: (v) => setState(() => _sort = v),
                    itemBuilder: (c) => [
                      for (final (value, label) in [
                        (SortBy.newest, c.tr('Newest', '최신순')),
                        (SortBy.oldest, c.tr('Oldest', '오래된순')),
                        (SortBy.name, c.tr('Name', '이름순')),
                        (SortBy.size, c.tr('Largest', '큰 순')),
                      ])
                        PopupMenuItem(value: value, child: Text(label)),
                    ],
                  ),
                  IconButton(
                    tooltip: context.tr('Settings', '설정'),
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const SettingsPage(),
                      ),
                    ),
                  ),
                ],
              ),
        bottomNavigationBar: selecting
            ? null
            : ActionDock(
                action: ActionDot(
                  icon: Icons.add,
                  tooltip: context.tr('Add', '가져오기'),
                  onPressed: _add,
                ),
                title: context.tr('Add photos or videos', '사진·동영상 가져오기'),
                caption: context.tr(
                  'Items: ${vault.length}',
                  '항목 ${vault.length}개',
                ),
                onTap: _add,
                trailing: IconButton(
                  tooltip: context.tr('Lock', '잠그기'),
                  icon: const Icon(Icons.lock_outline),
                  onPressed: _session.lock,
                ),
              ),
        body: SafeArea(
          child: Column(
            children: [
              if (vault.indexWasDamaged ||
                  vault.recovered > 0 ||
                  vault.unreadable > 0)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    context.tr(
                      'The list was checked against the files: '
                          '${vault.recovered} recovered, ${vault.unreadable} '
                          'unreadable (kept).',
                      '목록을 파일과 대조했습니다. ${vault.recovered}개 복구, '
                          '${vault.unreadable}개 읽기 불가(보관 중).',
                    ),
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: SlGap.s),
                child: Row(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text(context.tr('All', '전체')),
                      selected: _folder == null,
                      onSelected: (_) => setState(() => _folder = null),
                    ),
                    for (final f in vault.folders)
                      GestureDetector(
                        onLongPress: () => _editFolder(vault, f),
                        child: ChoiceChip(
                          label: Text(f.name),
                          selected: _folder == f.id,
                          onSelected: (_) => setState(() => _folder = f.id),
                        ),
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.create_new_folder_outlined),
                      label: Text(context.tr('New folder', '새 폴더')),
                      onPressed: () => _newFolder(vault),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            context.tr(
                              'Nothing here. Tap + to add photos or videos.',
                              '항목이 없습니다. +를 눌러 사진이나 동영상을 가져오세요.',
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.all(SlGap.s),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 128,
                              mainAxisSpacing: SlGap.xs,
                              crossAxisSpacing: SlGap.xs,
                            ),
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final item = items[i];
                          return Semantics(
                            label: item.name,
                            selected: _selected.contains(item.id),
                            child: GestureDetector(
                              key: ValueKey(item.id),
                              onLongPress: () => _toggle(item.id),
                              onTap: () => selecting
                                  ? _toggle(item.id)
                                  : Navigator.push(
                                      context,
                                      MaterialPageRoute<void>(
                                        builder: (_) =>
                                            ViewerPage(ids: ids, first: i),
                                      ),
                                    ),
                              child: ClipRRect(
                                borderRadius: slCorners,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Thumbnail(vault: vault, item: item),
                                    if (_selected.contains(item.id))
                                      ColoredBox(
                                        color: scheme.primary.withValues(
                                          alpha: 0.4,
                                        ),
                                        child: Icon(
                                          Icons.check_circle,
                                          color: scheme.onPrimary,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
