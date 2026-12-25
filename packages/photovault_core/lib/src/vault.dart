/// The items of an unlocked vault: import, export, folders and backup.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'blob.dart';
import 'index.dart';
import 'keyring.dart';

/// Runs heavy work. The app passes one backed by an isolate.
typedef Runner = Future<R> Function<R>(Future<R> Function() job);

Future<R> _inline<R>(Future<R> Function() job) => job();

/// A picked file that is not in the vault yet.
class ImportSource {
  ImportSource({
    required this.ref,
    required this.name,
    required this.isVideo,
    required this.materialize,
  });

  /// Identifies the original to the platform, for deleting it.
  final String ref;
  final String name;
  final bool isVideo;

  /// A temporary readable copy. The vault deletes it afterwards.
  final Future<File> Function() materialize;
}

/// An original whose encrypted copy was read back and matched. The platform
/// must check that the original still has this content before removing it.
typedef VerifiedOriginal = ({String ref, String sha256, int size});

/// Asks the system to delete originals and returns the refs it deleted.
typedef OriginalDeleter = Future<Set<String>> Function(
    List<VerifiedOriginal> originals);

class ImportReport {
  final List<String> added = [];
  final List<String> failed = [];

  /// Sources not added because the vault already holds the same bytes.
  int duplicates = 0;

  /// Originals that were asked for and are gone.
  int deleted = 0;

  /// Imported items whose original is still where it was.
  int kept = 0;
  bool cancelled = false;
}

class BackupReport {
  int restored = 0;
  int skipped = 0;
  int failed = 0;
}

class WrongPassword implements Exception {
  const WrongPassword();
}

class Cancelled implements Exception {
  const Cancelled();
}

enum SortBy { newest, oldest, name, size }

const minBackupPasswordLength = 8;
const _backupMagic = [0x50, 0x56, 0x4B, 0x31];
const _backupEnd = [0x50, 0x56, 0x45, 0x4E];

// The jobs are built by top-level functions so that only their arguments are
// sent to another isolate.
Future<void> Function() _encryptJob(
  List<int> key,
  String id,
  String source,
  String target,
  String name,
  bool isVideo,
  int added,
  int chunkSize,
) =>
    () async {
      final digest = await digestFile(File(source));
      await writeBlob(
        masterKey: key,
        id: id,
        meta: BlobMeta(
          name: name,
          isVideo: isVideo,
          added: added,
          size: digest.size,
          sha256: digest.sha256,
        ),
        source: File(source),
        target: File(target),
        chunkSize: chunkSize,
      );
    };

/// Reads the encrypted copy back and compares it with the source.
Future<BlobMeta> Function() _verifyJob(
  List<int> key,
  String id,
  String copy,
  String source,
) =>
    () async {
      final meta = await readBlob(key, id, File(copy));
      final digest = await digestFile(File(source));
      if (digest.sha256 != meta.sha256 || digest.size != meta.size) {
        throw const CorruptData('the copy differs from the original');
      }
      return meta;
    };

Future<void> Function() _decryptJob(
  List<int> key,
  String id,
  String source,
  String target,
) =>
    () async {
      final part = File('$target.part');
      final output = await part.open(mode: FileMode.write);
      try {
        await readBlob(key, id, File(source), (plain) async {
          await output.writeFrom(plain);
        });
        await output.flush();
      } catch (_) {
        await output.close();
        await part.delete();
        rethrow;
      }
      await output.close();
      await part.rename(target);
    };

Future<Uint8List> Function() _readJob(List<int> key, String id, String path) =>
    () async {
      final bytes = BytesBuilder(copy: false);
      await readBlob(key, id, File(path), (plain) async => bytes.add(plain));
      return bytes.takeBytes();
    };

Future<Uint8List> Function() _passwordJob(
  String password,
  List<int> salt,
  int iterations,
) =>
    () => passwordKey(password, salt, iterations);

class Vault {
  Vault._(this.dir, this._key, this._run, this.chunkSize)
      : _store = IndexStore(dir, _key);

  final Directory dir;
  final Uint8List _key;
  final Runner _run;
  final int chunkSize;
  final IndexStore _store;
  late VaultIndex _index;

  /// Items found on disk that the index did not list.
  int recovered = 0;

  /// Files that cannot be opened. They are left where they are.
  int unreadable = 0;
  bool indexWasDamaged = false;

  /// Called on the written copy before it is checked. For tests.
  Future<void> Function(File copy)? debugAfterWrite;

  /// Opens the vault and takes back any file the index lost track of.
  static Future<Vault> open(
    Directory dir,
    Uint8List masterKey, {
    Runner run = _inline,
    int chunkSize = defaultChunkSize,
  }) async {
    final vault = Vault._(dir, masterKey, run, chunkSize);
    await vault._load();
    return vault;
  }

  Directory get _blobs => Directory('${dir.path}/blobs');
  Directory get _thumbs => Directory('${dir.path}/thumbs');
  File blobFile(String id) => File('${_blobs.path}/$id.pvb');
  File _thumbFile(String id) => File('${_thumbs.path}/$id.pvt');

  Future<void> _load() async {
    await _blobs.create(recursive: true);
    await _thumbs.create(recursive: true);
    final loaded = await _store.load();
    _index = loaded.index;
    indexWasDamaged = loaded.damaged;
    await for (final entry in _blobs.list()) {
      if (entry is! File) continue;
      final file = entry.uri.pathSegments.last;
      // A .part file never passed verification, so its original still exists.
      if (file.endsWith('.part')) {
        await entry.delete();
        continue;
      }
      if (!file.endsWith('.pvb')) continue;
      final id = file.substring(0, file.length - 4);
      if (!isValidId(id) || _index.items.containsKey(id)) continue;
      try {
        final meta = await readBlobMeta(_key, id, entry);
        _index.items[id] = VaultItem.fromMeta(id, meta);
        recovered++;
      } on CorruptData {
        unreadable++;
      } on FileSystemException {
        unreadable++;
      }
    }
    if (recovered > 0 || indexWasDamaged) {
      try {
        await _store.save(_index);
      } on FileSystemException {
        // A full disk must not keep the vault closed.
      }
    }
  }

  List<VaultFolder> get folders => List.unmodifiable(_index.folders);
  int get length => _index.items.length;
  VaultItem? item(String id) => _index.items[id];

  /// Items of [folder] (all items when null). [query] matches the name or the
  /// date it was added, written as 2026-01-31.
  List<VaultItem> items({
    String? folder,
    String query = '',
    SortBy sort = SortBy.newest,
  }) {
    final q = query.trim().toLowerCase();
    final found = _index.items.values.where(
      (i) =>
          (folder == null || i.folder == folder) &&
          (q.isEmpty ||
              i.name.toLowerCase().contains(q) ||
              dateText(i.added).contains(q)),
    );
    return found.toList()
      ..sort(
        (a, b) => switch (sort) {
          SortBy.newest => b.added.compareTo(a.added),
          SortBy.oldest => a.added.compareTo(b.added),
          SortBy.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          SortBy.size => b.size.compareTo(a.size),
        },
      );
  }

  static String dateText(int milliseconds) =>
      DateTime.fromMillisecondsSinceEpoch(
        milliseconds,
      ).toIso8601String().substring(0, 10);

  /// Copies each source into the vault, reads the copy back, saves the index,
  /// and only then hands the verified originals to [deleteOriginals]. Nothing
  /// is deleted when the import is cancelled.
  Future<ImportReport> importAll(
    List<ImportSource> sources, {
    String? folder,
    OriginalDeleter? deleteOriginals,
    bool Function()? cancelled,
    void Function(int done, int total)? onProgress,
    Future<void> Function(VaultItem item, File plain)? onImported,
  }) async {
    final report = ImportReport();
    final verified = <VerifiedOriginal>[];
    var unsaved = 0;
    for (final (i, source) in sources.indexed) {
      if (cancelled?.call() ?? false) {
        report.cancelled = true;
        break;
      }
      onProgress?.call(i, sources.length);
      File? plain;
      final id = newId();
      final part = File('${_blobs.path}/$id.part');
      try {
        plain = await source.materialize();
        await _run(
          _encryptJob(
            _key,
            id,
            plain.path,
            part.path,
            source.name,
            source.isVideo,
            DateTime.now().millisecondsSinceEpoch,
            chunkSize,
          ),
        );
        await debugAfterWrite?.call(part);
        final meta = await _run(_verifyJob(_key, id, part.path, plain.path));
        if (await _holds(meta, plain.path)) {
          await part.delete();
          report.duplicates++;
          verified.add((ref: source.ref, sha256: meta.sha256, size: meta.size));
          continue;
        }
        await part.rename(blobFile(id).path);
        final item = VaultItem.fromMeta(id, meta, folder: folder);
        _index.items[id] = item;
        report.added.add(id);
        verified.add((ref: source.ref, sha256: meta.sha256, size: meta.size));
        if (++unsaved == 20) {
          await _store.save(_index);
          unsaved = 0;
        }
        try {
          await onImported?.call(item, plain);
        } on Exception {
          // A missing thumbnail does not make the import fail.
        }
      } on Exception {
        report.failed.add(source.name);
        if (await part.exists()) await part.delete();
      } finally {
        if (plain != null && await plain.exists()) await plain.delete();
      }
    }
    onProgress?.call(
        report.added.length + report.duplicates + report.failed.length,
        sources.length);
    // Throws when the index cannot be written: then nothing is deleted.
    await _store.save(_index);
    if (deleteOriginals != null && !report.cancelled && verified.isNotEmpty) {
      try {
        report.deleted = (await deleteOriginals(verified)).length;
      } on Exception {
        report.deleted = 0;
      }
    }
    report.kept = report.added.length + report.duplicates - report.deleted;
    return report;
  }

  /// Whether an item with the same bytes exists and its copy still reads back.
  /// A damaged copy does not count, so the source is imported again.
  Future<bool> _holds(BlobMeta meta, String source) async {
    final same = [
      for (final item in _index.items.values)
        if (item.sha256 == meta.sha256 && item.size == meta.size) item.id,
    ];
    for (final id in same) {
      try {
        await _run(_verifyJob(_key, id, blobFile(id).path, source));
        return true;
      } on Exception {
        // Try the next one.
      }
    }
    return false;
  }

  /// Writes the plain file to [target], only if all of it checks out.
  Future<void> decryptTo(String id, File target) =>
      _run(_decryptJob(_key, id, blobFile(id).path, target.path));

  /// For photos, which are small enough to hold in memory.
  Future<Uint8List> readBytes(String id) =>
      _run(_readJob(_key, id, blobFile(id).path));

  Future<void> setThumbnail(String id, List<int> bytes) async =>
      writeAtomic(_thumbFile(id), await seal(_key, bytes, 'thumb:$id'));

  Future<Uint8List?> thumbnail(String id) async {
    try {
      return await unseal(
        _key,
        await _thumbFile(id).readAsBytes(),
        'thumb:$id',
      );
    } on FileSystemException {
      return null;
    } on CorruptData {
      return null;
    }
  }

  Future<void> rename(String id, String name) {
    _index.items[id]?.name = name;
    return _store.save(_index);
  }

  Future<void> move(Iterable<String> ids, String? folder) {
    for (final id in ids) {
      _index.items[id]?.folder = folder;
    }
    return _store.save(_index);
  }

  /// The index is saved first, so a crash here can only bring an item back.
  Future<void> delete(Iterable<String> ids) async {
    final gone = ids.toList();
    gone.forEach(_index.items.remove);
    await _store.save(_index);
    for (final id in gone) {
      for (final file in [blobFile(id), _thumbFile(id)]) {
        if (await file.exists()) await file.delete();
      }
    }
  }

  Future<VaultFolder> createFolder(String name) async {
    final folder = VaultFolder(newId(), name);
    _index.folders.add(folder);
    await _store.save(_index);
    return folder;
  }

  Future<void> renameFolder(String id, String name) {
    for (final f in _index.folders) {
      if (f.id == id) f.name = name;
    }
    return _store.save(_index);
  }

  /// Its items stay in the vault.
  Future<void> deleteFolder(String id) {
    _index.folders.removeWhere((f) => f.id == id);
    for (final item in _index.items.values) {
      if (item.folder == id) item.folder = null;
    }
    return _store.save(_index);
  }

  /// Writes everything to one file protected by [password] alone, so it opens
  /// on another device, then reads that file back. Returns how many damaged
  /// items the backup does not hold in a restorable form.
  Future<int> exportBackup(
    File target,
    String password, {
    int iterations = pinIterations,
    bool Function()? cancelled,
    void Function(int done, int total)? onProgress,
  }) async {
    if (password.length < minBackupPasswordLength) {
      throw ArgumentError('password too short');
    }
    final salt = randomBytes(16);
    final wrapping = await _run(_passwordJob(password, salt, iterations));
    final backupKey = randomBytes(32);
    final ids = <String>[];
    var damaged = 0;
    for (final id in _index.items.keys.toList()) {
      try {
        await readBlobMeta(_key, id, blobFile(id));
        ids.add(id);
      } on CorruptData {
        damaged++;
      } on FileSystemException {
        damaged++;
      }
    }
    final sealedIndex = await _index.encode(backupKey, 'backup-index');
    final output = await target.open(mode: FileMode.write);
    try {
      await output.writeFrom(_backupMagic);
      await output.writeFrom(salt);
      await output.writeFrom(u32(iterations));
      await output.writeFrom(await seal(wrapping, backupKey, 'backup'));
      await output.writeFrom(u32(sealedIndex.length));
      await output.writeFrom(sealedIndex);
      await output.writeFrom(u32(ids.length));
      for (final (i, id) in ids.indexed) {
        if (cancelled?.call() ?? false) throw const Cancelled();
        onProgress?.call(i, ids.length);
        final input = await blobFile(id).open();
        try {
          final length = await input.length();
          await output.writeFrom(u32(id.length));
          await output.writeFrom(utf8.encode(id));
          await output.writeFrom(u64(length));
          await rewrapBlob(
            input: input,
            length: length,
            output: output,
            fromKey: _key,
            toKey: backupKey,
            id: id,
          );
        } finally {
          await input.close();
        }
      }
      await output.writeFrom(_backupEnd);
      await output.flush();
    } finally {
      await output.close();
    }
    final check = await _readBackup(target, password, null, cancelled);
    if (check.restored + check.failed != ids.length) {
      throw const CorruptData('the backup could not be verified');
    }
    return damaged + check.failed;
  }

  /// Adds the items of a backup that are not here yet.
  Future<BackupReport> importBackup(
    File source,
    String password, {
    bool Function()? cancelled,
    void Function(int done, int total)? onProgress,
  }) =>
      _readBackup(source, password, this, cancelled, onProgress);

  /// With [into] null this only verifies the file.
  Future<BackupReport> _readBackup(
    File source,
    String password,
    Vault? into, [
    bool Function()? cancelled,
    void Function(int done, int total)? onProgress,
  ]) async {
    final report = BackupReport();
    final input = await source.open();
    try {
      final magic = await readExactly(input, 4);
      if (magic.join() != _backupMagic.join()) {
        throw const CorruptData('not a backup file');
      }
      final salt = await readExactly(input, 16);
      final iterations = await readU32(input);
      if (iterations < 1 || iterations > 10000000) {
        throw const CorruptData('bad header');
      }
      final wrapping = await _run(_passwordJob(password, salt, iterations));
      final Uint8List backupKey;
      try {
        backupKey = await unseal(
          wrapping,
          await readExactly(input, wrappedKeyLength),
          'backup',
        );
      } on CorruptData {
        throw const WrongPassword();
      }
      final indexLength = await readU32(input);
      if (indexLength > 64 * 1024 * 1024) {
        throw const CorruptData('bad index length');
      }
      final index = await VaultIndex.decode(
        backupKey,
        await readExactly(input, indexLength),
        'backup-index',
      );
      if (into != null) {
        for (final folder in index.folders) {
          if (!into._index.folders.any((f) => f.id == folder.id)) {
            into._index.folders.add(folder);
          }
        }
      }
      final count = await readU32(input);
      try {
        for (var i = 0; i < count; i++) {
          if (cancelled?.call() ?? false) throw const Cancelled();
          onProgress?.call(i, count);
          if (await readU32(input) != 32) throw const CorruptData('bad id');
          final id = utf8.decode(await readExactly(input, 32));
          if (!isValidId(id)) throw const CorruptData('bad id');
          final length = ByteData.sublistView(
            await readExactly(input, 8),
          ).getUint64(0);
          final end = await input.position() + length;
          if (length < 0 || end > await input.length()) {
            throw const CorruptData('truncated');
          }
          if (into != null &&
              into._index.items.containsKey(id) &&
              await into.blobFile(id).exists()) {
            report.skipped++;
          } else {
            await _restore(input, length, backupKey, id, index, into, report);
          }
          await input.setPosition(end);
        }
        final last = await readExactly(input, 4);
        if (last.join() != _backupEnd.join()) {
          throw const CorruptData('truncated');
        }
      } finally {
        // Whatever was restored is listed, even when the rest fails.
        if (into != null) await into._store.save(into._index);
      }
      return report;
    } finally {
      await input.close();
    }
  }

  Future<void> _restore(
    RandomAccessFile input,
    int length,
    Uint8List backupKey,
    String id,
    VaultIndex index,
    Vault? into,
    BackupReport report,
  ) async {
    final part = File('${_blobs.path}/$id.check.part');
    try {
      final output = await part.open(mode: FileMode.write);
      try {
        await rewrapBlob(
          input: input,
          length: length,
          output: output,
          fromKey: backupKey,
          toKey: _key,
          id: id,
        );
        await output.flush();
      } finally {
        await output.close();
      }
      final meta = await readBlob(_key, id, part);
      if (into != null) {
        await part.rename(into.blobFile(id).path);
        into._index.items[id] = index.items[id] ?? VaultItem.fromMeta(id, meta);
      }
      report.restored++;
    } on CorruptData {
      report.failed++;
    } finally {
      if (await part.exists()) await part.delete();
    }
  }
}
