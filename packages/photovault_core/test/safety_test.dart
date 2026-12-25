import 'dart:io';
import 'dart:typed_data';

import 'package:photovault_core/photovault_core.dart';
import 'package:test/test.dart';

// Low iteration counts keep the tests fast; the app uses pinIterations.
const _fast = 2;
final _secret = List<int>.filled(32, 7);

void main() {
  late Directory root;
  late Directory dir;
  late Uint8List key;
  late Vault vault;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pv');
    dir = Directory('${root.path}/vault');
    key = await Keyring(dir, iterations: _fast).create('123456', _secret);
    vault = await Vault.open(dir, key, chunkSize: 16);
  });
  tearDown(() => root.delete(recursive: true));

  Future<Vault> reopen() => Vault.open(dir, key, chunkSize: 16);

  ImportSource source(String name, List<int> bytes) => ImportSource(
        ref: 'ref:$name',
        name: name,
        isVideo: false,
        materialize: () =>
            File('${root.path}/$name').writeAsBytes(bytes, flush: true),
      );

  final content = List<int>.generate(100, (i) => i);

  Future<String> add(String name) async =>
      (await vault.importAll([source(name, content)])).added.single;

  Future<void> flip(File file, int fromEnd) async {
    final bytes = await file.readAsBytes();
    bytes[bytes.length - fromEnd] ^= 1;
    await file.writeAsBytes(bytes, flush: true);
  }

  group('originals are deleted only after the copy is verified', () {
    test('verified copies are handed to the deleter after the save', () async {
      final asked = <VerifiedOriginal>[];
      final report = await vault.importAll(
        [source('a', content), source('b', [])],
        deleteOriginals: (originals) async {
          asked.addAll(originals);
          expect((await reopen()).length, 2);
          return {for (final o in originals) o.ref};
        },
      );
      expect(asked.map((o) => o.ref), ['ref:a', 'ref:b']);
      expect(asked.first.size, 100);
      expect(report.deleted, 2);
    });

    for (final (label, damage) in <(String, Future<void> Function(File))>[
      ('a flipped bit', (f) => flip(f, 3)),
      (
        'a truncated copy',
        (f) async {
          final bytes = await f.readAsBytes();
          await f.writeAsBytes(bytes.sublist(0, bytes.length - 36));
        },
      ),
    ]) {
      test('$label keeps the original', () async {
        vault.debugAfterWrite = damage;
        var called = false;
        final report = await vault.importAll(
          [source('a', content)],
          deleteOriginals: (_) async {
            called = true;
            return {};
          },
        );
        expect(called, isFalse);
        expect(report.failed, ['a']);
        expect((await reopen()).length, 0);
      });
    }

    test('nothing is deleted when cancelled', () async {
      var calls = 0;
      var called = false;
      await vault.importAll(
        [source('a', content), source('b', content)],
        cancelled: () => calls++ > 0,
        deleteOriginals: (_) async {
          called = true;
          return {};
        },
      );
      expect(called, isFalse);
    });

    test('nothing is deleted when the index cannot be saved', () async {
      await Directory('${dir.path}/index.tmp').create();
      var called = false;
      await expectLater(
        vault.importAll(
          [source('a', content)],
          deleteOriginals: (_) async {
            called = true;
            return {};
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(called, isFalse);
    });
  });

  group('a damaged index does not orphan files', () {
    test('both versions lost: items are rebuilt from the files', () async {
      final a = await add('a');
      final b = await add('b');
      await File('${dir.path}/index.pvi').writeAsString('garbage');
      await File('${dir.path}/index.prev').writeAsString('garbage');
      final again = await reopen();
      expect(again.indexWasDamaged, isTrue);
      expect(again.items().map((i) => i.id).toSet(), {a, b});
      expect(again.item(a)!.name, 'a');
      expect(await again.readBytes(a), content);
      expect(
        dir.listSync().any((e) => e.path.contains('index.broken-')),
        isTrue,
      );
    });

    test('the previous version keeps folders', () async {
      final folder = await vault.createFolder('trip');
      final a = await add('a');
      await vault.move([a], folder.id);
      await vault.rename(a, 'renamed');
      await File('${dir.path}/index.pvi').writeAsString('garbage');
      final again = await reopen();
      expect(again.item(a)!.folder, folder.id);
      expect(again.folders.single.name, 'trip');
    });

    test('an unreadable file is left in place', () async {
      final a = await add('a');
      await File('${dir.path}/index.pvi').delete();
      await flip(vault.blobFile(a), vault.blobFile(a).lengthSync() - 8);
      final again = await reopen();
      expect(again.unreadable, 1);
      expect(vault.blobFile(a).existsSync(), isTrue);
    });
  });

  group('the vault opens after an interrupted PIN change', () {
    Keyring ring() => Keyring(dir, iterations: _fast);

    test('old PIN before the change, new PIN after', () async {
      await ring().changePin(key, '654321', _secret);
      expect(await ring().unlock('123456', _secret), isNull);
      expect(await ring().unlock('654321', _secret), key);
    });

    test('a half written new file leaves the old PIN working', () async {
      await File('${dir.path}/keys.new').writeAsString('{"v":1,"sa');
      expect(await ring().unlock('123456', _secret), key);
    });

    test('stopped before the spare copy: the new PIN works', () async {
      final old = await ring().backupFile.readAsBytes();
      await ring().changePin(key, '654321', _secret);
      await ring().backupFile.writeAsBytes(old);
      expect(await ring().unlock('123456', _secret), isNull);
      expect(await ring().unlock('654321', _secret), key);
    });

    test('a damaged key file falls back to the spare copy', () async {
      await ring().file.writeAsString('garbage');
      expect(await ring().unlock('123456', _secret), key);
      expect(await ring().matches(key), isTrue);
      expect(await ring().matches(List.filled(32, 1)), isFalse);
    });

    test('a new vault never replaces an existing one', () async {
      await add('a');
      await ring().file.delete();
      await ring().backupFile.delete();
      await expectLater(
        ring().create('111111', _secret),
        throwsA(isA<VaultDamaged>()),
      );
    });
  });

  test('wrong PINs make the wait longer and survive a restart', () async {
    var now = DateTime(2026);
    Lockout lockout() =>
        Lockout(File('${dir.path}/attempts.json'), now: () => now);
    for (var i = 0; i < 5; i++) {
      await lockout().attempt();
    }
    expect(await lockout().remaining(), const Duration(seconds: 30));
    await lockout().attempt();
    expect(await lockout().remaining(), const Duration(seconds: 60));
    now = now.add(const Duration(minutes: 2));
    expect(await lockout().remaining(), Duration.zero);
  });

  test('a backup restores into another vault', () async {
    final folder = await vault.createFolder('trip');
    final a = await add('a');
    await vault.move([a], folder.id);
    final file = File('${root.path}/backup');
    await vault.exportBackup(file, 'long password', iterations: _fast);

    final otherDir = Directory('${root.path}/other');
    final otherKey = await Keyring(
      otherDir,
      iterations: _fast,
    ).create('999999', _secret);
    final other = await Vault.open(otherDir, otherKey);
    await expectLater(
      other.importBackup(file, 'wrong password'),
      throwsA(isA<WrongPassword>()),
    );
    final report = await other.importBackup(file, 'long password');
    expect(report.restored, 1);
    expect(other.item(a)!.folder, folder.id);
    expect(await other.readBytes(a), content);
    expect((await other.importBackup(file, 'long password')).skipped, 1);
  });
}
