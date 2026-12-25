/// The master key, wrapped by a key made from the PIN and a device secret.
///
/// The master key never changes, so changing the PIN rewrites one small file
/// and never touches the items.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'blob.dart';

const pinIterations = 600000;
const minPinLength = 6;

/// The vault exists but its key cannot be read. Nothing may be overwritten.
class VaultDamaged implements Exception {
  const VaultDamaged(this.message);
  final String message;
  @override
  String toString() => 'VaultDamaged: $message';
}

bool isValidPin(String pin) =>
    RegExp('^[0-9]{$minPinLength,32}\$').hasMatch(pin);

Future<Uint8List> passwordKey(
  String password,
  List<int> salt,
  int iterations,
) async {
  final key = await Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: iterations,
    bits: 256,
  ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  return Uint8List.fromList(await key.extractBytes());
}

Future<Uint8List> _wrappingKey(
  String pin,
  List<int> salt,
  int iterations,
  List<int> deviceSecret,
) async {
  final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
    secretKey: SecretKey(await passwordKey(pin, salt, iterations)),
    nonce: deviceSecret,
    info: utf8.encode('photovault-pin'),
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// Writes through a temporary file, so the target is old or new, never half.
Future<void> writeAtomic(File file, List<int> bytes) async {
  final temp = File('${file.path}.tmp');
  await temp.writeAsBytes(bytes, flush: true);
  await temp.rename(file.path);
}

class _Record {
  const _Record(this.salt, this.iterations, this.wrapped);

  final String salt;
  final int iterations;
  final String wrapped;

  Future<String> _check() async => base64Encode(
        (await Sha256().hash(utf8.encode('$salt|$iterations|$wrapped'))).bytes,
      );

  Future<List<int>> encode() async => utf8.encode(
        jsonEncode({
          'v': 1,
          'salt': salt,
          'iterations': iterations,
          'key': wrapped,
          'check': await _check(),
        }),
      );

  /// Null when the file is missing or damaged.
  static Future<_Record?> read(File file) async {
    try {
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final record = _Record(
        j['salt'] as String,
        j['iterations'] as int,
        j['key'] as String,
      );
      return j['check'] == await record._check() ? record : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<Uint8List?> open(String pin, List<int> deviceSecret) async {
    final key = await _wrappingKey(
      pin,
      base64Decode(salt),
      iterations,
      deviceSecret,
    );
    try {
      return await unseal(key, base64Decode(wrapped), 'master');
    } on CorruptData {
      return null;
    }
  }
}

class Keyring {
  Keyring(this.dir, {this.iterations = pinIterations});

  /// The vault folder.
  final Directory dir;
  final int iterations;

  File get file => File('${dir.path}/keys.json');
  File get backupFile => File('${dir.path}/keys.bak');

  /// True when anything here would be lost by creating a new vault.
  Future<bool> exists() async {
    if (await file.exists() || await backupFile.exists()) return true;
    final blobs = Directory('${dir.path}/blobs');
    if (!await blobs.exists()) return false;
    return !await blobs.list().where((e) => e.path.endsWith('.pvb')).isEmpty;
  }

  /// Makes a new vault and returns its master key.
  Future<Uint8List> create(String pin, List<int> deviceSecret) async {
    if (await exists()) throw const VaultDamaged('a vault is already here');
    await dir.create(recursive: true);
    final master = randomBytes(32);
    await writeAtomic(_checkFile, await seal(master, const [1], 'check'));
    await _write(master, pin, deviceSecret);
    return master;
  }

  /// The master key, or null for a wrong PIN.
  Future<Uint8List?> unlock(String pin, List<int> deviceSecret) async {
    final current = await _Record.read(file);
    final record = current ?? await _Record.read(backupFile);
    if (record == null) throw const VaultDamaged('the key file is unreadable');
    final master = await record.open(pin, deviceSecret);
    if (master != null) {
      // Repairs whichever copy was lost or left behind.
      try {
        await writeAtomic(
          current == null ? file : backupFile,
          await record.encode(),
        );
      } on FileSystemException {
        // A full disk must not keep the vault closed.
      }
    }
    return master;
  }

  File get _checkFile => File('${dir.path}/check.bin');

  /// Whether a key kept elsewhere (biometrics) belongs to this vault. Opening
  /// with another key would treat every file as damaged.
  Future<bool> matches(List<int> master) async {
    try {
      await unseal(master, await _checkFile.readAsBytes(), 'check');
      return true;
    } on CorruptData {
      return false;
    } on FileSystemException {
      return false;
    }
  }

  /// Until the last rename the old PIN works; from then on the new one does.
  Future<void> changePin(
    Uint8List master,
    String newPin,
    List<int> deviceSecret,
  ) =>
      _write(master, newPin, deviceSecret);

  Future<void> _write(
    Uint8List master,
    String pin,
    List<int> deviceSecret,
  ) async {
    if (!isValidPin(pin)) throw ArgumentError('PIN needs $minPinLength digits');
    final salt = randomBytes(16);
    final key = await _wrappingKey(pin, salt, iterations, deviceSecret);
    final record = _Record(
      base64Encode(salt),
      iterations,
      base64Encode(await seal(key, master, 'master')),
    );
    final temp = File('${dir.path}/keys.new');
    await temp.writeAsBytes(await record.encode(), flush: true);
    // Read back what is on disk before it replaces the working key file.
    final written = await (await _Record.read(temp))?.open(pin, deviceSecret);
    if (written == null || written.join(',') != master.join(',')) {
      throw const VaultDamaged('the new key file could not be verified');
    }
    await temp.rename(file.path);
    await writeAtomic(backupFile, await record.encode());
  }
}

/// Waiting time after wrong PINs. Kept on disk so a restart does not reset it.
class Lockout {
  Lockout(this.file, {DateTime Function()? now}) : now = now ?? DateTime.now;

  final File file;
  final DateTime Function() now;

  static const _waits = [30, 60, 300, 900, 3600];

  static Duration waitAfter(int failures) => failures < 5
      ? Duration.zero
      : Duration(seconds: _waits[(failures - 5).clamp(0, _waits.length - 1)]);

  Future<({int failures, int at})> _read() async {
    try {
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return (failures: j['failures'] as int, at: j['at'] as int);
    } on FileSystemException {
      return (failures: 0, at: 0);
    } on FormatException {
      return (failures: 0, at: 0);
    } on TypeError {
      return (failures: 0, at: 0);
    }
  }

  Future<Duration> remaining() async {
    final state = await _read();
    final wait = waitAfter(state.failures);
    final left = DateTime.fromMillisecondsSinceEpoch(
      state.at,
    ).add(wait).difference(now());
    if (left.isNegative) return Duration.zero;
    return left > wait ? wait : left;
  }

  /// Call before checking a PIN, so killing the app does not undo the count.
  Future<void> attempt() async {
    final state = await _read();
    await writeAtomic(
      file,
      utf8.encode(
        jsonEncode({
          'failures': state.failures + 1,
          'at': now().millisecondsSinceEpoch,
        }),
      ),
    );
  }

  Future<void> success() async {
    if (await file.exists()) await file.delete();
  }
}
