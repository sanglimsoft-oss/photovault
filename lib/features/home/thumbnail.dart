import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:photovault_core/photovault_core.dart';

/// A small PNG of an encoded picture, or null when it cannot be decoded.
Future<Uint8List?> makeThumbnail(Uint8List encoded) async {
  try {
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(encoded),
      getTargetSize: (width, height) => width < height
          ? const ui.TargetImageSize(width: 256)
          : const ui.TargetImageSize(height: 256),
    );
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    codec.dispose();
    return data?.buffer.asUint8List();
  } on Exception {
    return null;
  }
}

/// Decrypted thumbnails of one open vault, so that scrolling back does not
/// decrypt them again. The least recently used are dropped first.
final _caches = Expando<Map<String, Uint8List>>();
const _cacheSize = 200;

/// Drops the decrypted pictures kept in memory. Call when the vault locks.
void forgetThumbnails(Vault vault) {
  _caches[vault]?.clear();
  _caches[vault] = null;
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
}

class Thumbnail extends StatefulWidget {
  const Thumbnail({super.key, required this.vault, required this.item});

  final Vault vault;
  final VaultItem item;

  @override
  State<Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<Thumbnail> {
  late final Map<String, Uint8List> _cache = _caches[widget.vault] ??= {};
  late final Uint8List? _cached = _remember(_cache.remove(widget.item.id));
  late final Future<Uint8List?>? _bytes = _cached == null
      ? _load().then(_remember)
      : null;

  Uint8List? _remember(Uint8List? bytes) {
    if (bytes == null) return null;
    if (_cache.length >= _cacheSize) _cache.remove(_cache.keys.first);
    return _cache[widget.item.id] = bytes;
  }

  Future<Uint8List?> _load() async {
    final saved = await widget.vault.thumbnail(widget.item.id);
    if (saved != null || widget.item.isVideo) return saved;
    // Restored and recovered items have none yet.
    try {
      final made = await makeThumbnail(
        await widget.vault.readBytes(widget.item.id),
      );
      if (made != null) await widget.vault.setThumbnail(widget.item.id, made);
      return made;
    } on Exception {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    initialData: _cached,
    future: _bytes,
    builder: (context, snapshot) {
      final bytes = snapshot.data;
      if (bytes != null) return Image.memory(bytes, fit: BoxFit.cover);
      return ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Icon(
          widget.item.isVideo ? Icons.videocam_outlined : Icons.image_outlined,
        ),
      );
    },
  );
}
