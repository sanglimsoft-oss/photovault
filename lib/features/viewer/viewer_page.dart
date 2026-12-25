import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photovault_core/photovault_core.dart';
import 'package:video_player/video_player.dart';

import '../../core/tr.dart';
import '../../data/session.dart';
import '../home/actions.dart';
import '../home/dialogs.dart';

class ViewerPage extends ConsumerStatefulWidget {
  const ViewerPage({super.key, required this.ids, required this.first});

  final List<String> ids;
  final int first;

  @override
  ConsumerState<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends ConsumerState<ViewerPage> {
  late final _pages = PageController(initialPage: widget.first);
  late var _page = widget.first;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vault = ref.watch(sessionProvider).vault;
    final item = vault?.item(widget.ids[_page]);
    if (vault == null || item == null) return Scaffold(appBar: AppBar());
    return Scaffold(
      appBar: AppBar(
        title: Text(item.name, overflow: TextOverflow.ellipsis),
        actions: [
          Builder(
            builder: (c) => IconButton(
              tooltip: context.tr('Share', '공유'),
              icon: const Icon(Icons.share_outlined),
              onPressed: () => shareItems(c, ref, [item.id]),
            ),
          ),
          IconButton(
            tooltip: context.tr('Export', '내보내기'),
            icon: const Icon(Icons.save_alt),
            onPressed: () => saveItems(context, ref, [item.id]),
          ),
          IconButton(
            tooltip: context.tr('Rename', '이름 바꾸기'),
            icon: const Icon(Icons.edit_outlined),
            onPressed: () async {
              final name = await askText(
                context,
                context.tr('Rename', '이름 바꾸기'),
                initial: item.name,
              );
              if (name == null) return;
              await vault.rename(item.id, name);
              ref.read(sessionProvider.notifier).changed();
            },
          ),
          IconButton(
            tooltip: context.tr('Delete', '삭제'),
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              final navigator = Navigator.of(context);
              if (await deleteItems(context, ref, [item.id])) navigator.pop();
            },
          ),
        ],
      ),
      body: SafeArea(
        child: PageView.builder(
          controller: _pages,
          itemCount: widget.ids.length,
          onPageChanged: (p) => setState(() => _page = p),
          itemBuilder: (context, i) {
            final shown = vault.item(widget.ids[i]);
            if (shown == null) return const SizedBox();
            return shown.isVideo
                ? _Video(
                    key: ValueKey(shown.id),
                    vault: vault,
                    item: shown,
                    active: i == _page,
                  )
                : _Photo(key: ValueKey(shown.id), vault: vault, item: shown);
          },
        ),
      ),
    );
  }
}

Widget _cannotOpen(BuildContext context) => Center(
  child: Padding(
    padding: const EdgeInsets.all(24),
    child: Text(
      context.tr(
        'This file cannot be opened. It has not been removed.',
        '이 파일을 열 수 없습니다. 파일은 지우지 않았습니다.',
      ),
    ),
  ),
);

class _Photo extends StatefulWidget {
  const _Photo({super.key, required this.vault, required this.item});

  final Vault vault;
  final VaultItem item;

  @override
  State<_Photo> createState() => _PhotoState();
}

class _PhotoState extends State<_Photo> {
  late final Future<Uint8List> _bytes = widget.vault.readBytes(widget.item.id);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) {
      if (snapshot.hasError) return _cannotOpen(context);
      final bytes = snapshot.data;
      if (bytes == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return InteractiveViewer(
        maxScale: 8,
        child: Center(
          child: Image.memory(
            bytes,
            errorBuilder: (context, _, _) => _cannotOpen(context),
          ),
        ),
      );
    },
  );
}

/// The player needs a file, so a plain copy exists while the video is shown.
class _Video extends ConsumerStatefulWidget {
  const _Video({
    super.key,
    required this.vault,
    required this.item,
    required this.active,
  });

  final Vault vault;
  final VaultItem item;
  final bool active;

  @override
  ConsumerState<_Video> createState() => _VideoState();
}

class _VideoState extends ConsumerState<_Video> {
  late final Env _env = ref.read(envProvider);
  VideoPlayerController? _player;
  File? _file;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await _env.tempDir.create(recursive: true);
      final name = widget.item.name;
      final dot = name.lastIndexOf('.');
      final ext = dot < 0 ? 'mp4' : name.substring(dot + 1);
      final file = File(
        '${_env.tempDir.path}/play-${widget.item.id}.'
        '${ext.replaceAll(RegExp('[^A-Za-z0-9]'), '')}',
      );
      _file = file;
      await widget.vault.decryptTo(widget.item.id, file);
      // Closed while decrypting.
      if (!mounted) return _remove(file);
      final player = VideoPlayerController.file(file);
      _player = player;
      await player.initialize();
      if (mounted) setState(() {});
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _remove(File file) {
    if (file.existsSync()) file.deleteSync();
  }

  @override
  void didUpdateWidget(_Video old) {
    super.didUpdateWidget(old);
    if (!widget.active) _player?.pause();
  }

  @override
  void dispose() {
    _player?.dispose();
    final file = _file;
    if (file != null) _remove(file);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return _cannotOpen(context);
    final player = _player;
    if (player == null || !player.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: player.value.aspectRatio,
              child: VideoPlayer(player),
            ),
          ),
        ),
        VideoProgressIndicator(player, allowScrubbing: true),
        ValueListenableBuilder(
          valueListenable: player,
          builder: (context, value, _) => IconButton(
            iconSize: 40,
            tooltip: value.isPlaying
                ? context.tr('Pause', '일시 정지')
                : context.tr('Play', '재생'),
            icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
            onPressed: value.isPlaying ? player.pause : player.play,
          ),
        ),
      ],
    );
  }
}
