/// The list of items and folders, encrypted, with the previous version kept.
library;

import 'dart:convert';
import 'dart:io';

import 'blob.dart';

class VaultItem {
  VaultItem({
    required this.id,
    required this.name,
    required this.isVideo,
    required this.added,
    required this.size,
    required this.sha256,
    this.folder,
  });

  VaultItem.fromMeta(this.id, BlobMeta meta, {this.folder})
      : name = meta.name,
        isVideo = meta.isVideo,
        added = meta.added,
        size = meta.size,
        sha256 = meta.sha256;

  factory VaultItem.fromJson(Map<String, dynamic> j) => VaultItem(
        id: j['id'] as String,
        name: j['name'] as String,
        isVideo: j['video'] as bool,
        added: j['added'] as int,
        size: j['size'] as int,
        sha256: j['sha256'] as String,
        folder: j['folder'] as String?,
      );

  final String id;
  String name;
  final bool isVideo;
  final int added;
  final int size;
  final String sha256;
  String? folder;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'video': isVideo,
        'added': added,
        'size': size,
        'sha256': sha256,
        if (folder != null) 'folder': folder,
      };
}

class VaultFolder {
  VaultFolder(this.id, this.name);
  final String id;
  String name;
}

class VaultIndex {
  VaultIndex();

  factory VaultIndex.fromJson(Map<String, dynamic> j) {
    final index = VaultIndex();
    for (final f in (j['folders'] as List).cast<Map<String, dynamic>>()) {
      index.folders.add(VaultFolder(f['id'] as String, f['name'] as String));
    }
    for (final i in (j['items'] as List).cast<Map<String, dynamic>>()) {
      final item = VaultItem.fromJson(i);
      if (isValidId(item.id)) index.items[item.id] = item;
    }
    return index;
  }

  final List<VaultFolder> folders = [];
  final Map<String, VaultItem> items = {};

  Map<String, dynamic> toJson() => {
        'folders': [
          for (final f in folders) {'id': f.id, 'name': f.name},
        ],
        'items': [for (final i in items.values) i.toJson()],
      };

  Future<List<int>> encode(List<int> key, String aad) =>
      seal(key, utf8.encode(jsonEncode(toJson())), aad);

  /// Throws [CorruptData] for anything that is not a whole index.
  static Future<VaultIndex> decode(
    List<int> key,
    List<int> bytes,
    String aad,
  ) async {
    final plain = await unseal(key, asBytes(bytes), aad);
    try {
      return VaultIndex.fromJson(
        jsonDecode(utf8.decode(plain)) as Map<String, dynamic>,
      );
    } on FormatException {
      throw const CorruptData('bad index');
    } on TypeError {
      throw const CorruptData('bad index');
    }
  }
}

class IndexStore {
  IndexStore(this.dir, this.key);

  final Directory dir;
  final List<int> key;
  Future<void> _last = Future.value();

  static const _aad = 'vault-index';

  File get current => File('${dir.path}/index.pvi');
  File get previous => File('${dir.path}/index.prev');
  File get pending => File('${dir.path}/index.tmp');

  Future<VaultIndex?> _read(File file) async {
    try {
      return await VaultIndex.decode(key, await file.readAsBytes(), _aad);
    } on FileSystemException {
      return null;
    } on CorruptData {
      return null;
    }
  }

  /// The newest readable version. A damaged file is copied aside, never
  /// removed. [damaged] is true when the current version could not be used.
  Future<({VaultIndex index, bool damaged})> load() async {
    final found = await _read(current);
    if (found != null) return (index: found, damaged: false);
    var damaged = false;
    for (final file in [current, pending, previous]) {
      if (await file.exists()) damaged = true;
    }
    if (await current.exists()) await current.copy(_brokenPath());
    final other = await _read(pending) ?? await _read(previous);
    return (index: other ?? VaultIndex(), damaged: damaged);
  }

  String _brokenPath() =>
      '${dir.path}/index.broken-${DateTime.now().microsecondsSinceEpoch}';

  /// Saves run one after another.
  Future<void> save(VaultIndex index) {
    final next = _last.catchError((Object _) {}).then((_) async {
      await pending.writeAsBytes(await index.encode(key, _aad), flush: true);
      if (await current.exists()) {
        // Only a readable version may become the fallback.
        await current.rename(
          await _read(current) == null ? _brokenPath() : previous.path,
        );
      }
      await pending.rename(current.path);
    });
    _last = next;
    return next;
  }
}
