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

class Thumbnail extends StatefulWidget {
  const Thumbnail({super.key, required this.vault, required this.item});

  final Vault vault;
  final VaultItem item;

  @override
  State<Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<Thumbnail> {
  late final Future<Uint8List?> _bytes = _load();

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
