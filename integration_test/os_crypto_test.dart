// Runs on a device or simulator: what the Dart implementations write, the
// system ones read, and the other way round.
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:photovault/data/os_crypto.dart';
import 'package:photovault/data/session.dart';
import 'package:photovault_core/photovault_core.dart';

void useDart() => Cryptography.instance = DartCryptography.defaultInstance;

Uint8List pattern(int length) =>
    Uint8List.fromList(List.generate(length, (i) => (i * 31 + 7) & 0xff));

// Top level, so only the key is sent to the other isolate.
Future<Uint8List> Function() sealJob(Uint8List key) =>
    () => seal(key, pattern(10), 'worker');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final directions = {
    'Dart to system': (useDart, useOsCryptography),
    'system to Dart': (useOsCryptography, useDart),
  };
  final key = pattern(32);
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('pvos'));
  tearDown(() => dir.deleteSync(recursive: true));

  for (final MapEntry(key: name, value: (write, read)) in directions.entries) {
    group(name, () {
      // Around the plugin's own thresholds (2000 and 10000 bytes).
      test('sealed bytes of every size', () async {
        for (final size in [0, 1, 1999, 2000, 9999, 10000, 300000]) {
          write();
          final sealed = await seal(key, pattern(size), 'aad');
          read();
          expect(await unseal(key, sealed, 'aad'), pattern(size));
        }
      });

      test('a file in chunks, with its digest', () async {
        final source = File('${dir.path}/source')
          ..writeAsBytesSync(pattern(200001));
        final blob = File('${dir.path}/blob');
        final id = newId();
        write();
        final digest = await digestFile(source);
        await writeBlob(
          masterKey: key,
          id: id,
          meta: BlobMeta(
            name: 'a.jpg',
            isVideo: false,
            added: 1,
            size: digest.size,
            sha256: digest.sha256,
          ),
          source: source,
          target: blob,
          chunkSize: 65536,
        );
        read();
        final plain = BytesBuilder();
        await readBlob(key, id, blob, (part) async => plain.add(part));
        expect(plain.takeBytes(), pattern(200001));
        expect(await digestFile(source), digest);
      });

      test('the PIN and device secret open the same vault', () async {
        final ring = Keyring(dir, iterations: 1000);
        write();
        final master = await ring.create('123456', pattern(32));
        read();
        expect(await ring.unlock('123456', pattern(32)), master);
        expect(await ring.unlock('654321', pattern(32)), isNull);
      });

      test('a backup password with non ASCII characters', () async {
        for (final password in ['password', '비밀번호-pässwörd']) {
          write();
          final expected = await passwordKey(password, pattern(16), 1000);
          read();
          expect(await passwordKey(password, pattern(16), 1000), expected);
        }
      });
    });
  }

  test('damaged bytes are refused', () async {
    useOsCryptography();
    final sealed = await seal(key, pattern(100), 'aad');
    sealed[20] ^= 1;
    await expectLater(unseal(key, sealed, 'aad'), throwsA(isA<CorruptData>()));
  });

  test('the worker isolate uses the system too', () async {
    useOsCryptography();
    final sealed = await isolateRunner(sealJob(key));
    useDart();
    expect(await unseal(key, sealed, 'worker'), pattern(10));
  });
}
