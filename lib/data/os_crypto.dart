/// Makes `package:cryptography` use the operating system for everything the
/// vault does. AES-GCM goes through cryptography_flutter; SHA-256, PBKDF2 and
/// HKDF, which it does not cover, go through CryptoBridge in the native code.
library;

import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/services.dart';
import 'package:photovault_core/photovault_core.dart';

const _channel = MethodChannel('app.photovault/crypto');

/// Call once in every isolate that touches the vault.
void useOsCryptography() {
  // Flutter does this itself only in the main isolate.
  FlutterCryptography.registerWith();
  Cryptography.instance = OsCryptography();
}

class OsCryptography extends FlutterCryptography {
  OsCryptography({super.random});

  @override
  OsCryptography withRandom(Random? random) => OsCryptography(random: random);

  @override
  AesGcm aesGcm({
    int secretKeyLength = 32,
    int nonceLength = AesGcm.defaultNonceLength,
  }) {
    if (nonceLength != AesGcm.defaultNonceLength) {
      throw UnsupportedError('AES-GCM needs a 12 byte nonce');
    }
    return FlutterAesGcm(
      secretKeyLength: secretKeyLength,
      // By default the plugin keeps anything under 2000 bytes in Dart.
      channelPolicy: const CryptographyChannelPolicy(
        minLength: 0,
        maxLength: null,
      ),
      fallback: _NoFallback(),
    );
  }

  @override
  Sha256 sha256() => const _OsSha256();

  // Only names the hash for PBKDF2 and HKDF. The inherited one would be Dart.
  @override
  Hmac hmac(HashAlgorithm hashAlgorithm) => _OsHmac(hashAlgorithm);

  @override
  Pbkdf2 pbkdf2({
    required MacAlgorithm macAlgorithm,
    required int iterations,
    required int bits,
  }) {
    _requireSha256(macAlgorithm);
    return _OsPbkdf2(macAlgorithm, iterations, bits);
  }

  @override
  Hkdf hkdf({required Hmac hmac, required int outputLength}) {
    _requireSha256(hmac);
    return _OsHkdf(hmac, outputLength);
  }

  static void _requireSha256(MacAlgorithm mac) {
    if (mac is! Hmac || mac.hashAlgorithm is! Sha256) {
      throw UnsupportedError('only HMAC-SHA256');
    }
  }
}

/// Stands where the plugin would fall back to Dart, and fails instead.
class _NoFallback implements AesGcm {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('the system AES-GCM is unavailable');
}

Future<Uint8List> _bytes(String method, Map<String, Object> arguments) async =>
    (await _channel.invokeMethod<Uint8List>(method, arguments))!;

class _OsSha256 extends Sha256 {
  const _OsSha256() : super.constructor();

  @override
  Future<Hash> hash(List<int> input) async =>
      Hash(await _bytes('sha256', {'data': Uint8List.fromList(input)}));

  @override
  HashSink newHashSink() => _OsHashSink();

  @override
  DartSha256 toSync() => throw UnsupportedError('no Dart SHA-256');
}

class _OsHashSink extends HashSink implements AwaitableSink {
  _OsHashSink() {
    _id = _channel.invokeMethod<int>('hashStart').then((id) => id!);
    _ready = _id..ignore();
  }

  late final Future<int> _id;
  late Future<void> _ready;
  bool _closed = false;

  @override
  Future<void> get ready => _ready;

  @override
  void addSlice(List<int> chunk, int start, int end, bool isLast) {
    if (_closed) throw StateError('closed');
    // Copied now: the caller may reuse its buffer.
    final data = Uint8List.fromList(chunk.sublist(start, end));
    // An error stays in the chain and reaches whoever awaits it.
    _ready = _ready.then((_) async {
      await _channel.invokeMethod<void>('hashUpdate', {
        'id': await _id,
        'data': data,
      });
    })..ignore();
    if (isLast) close();
  }

  @override
  void close() => _closed = true;

  @override
  Future<Hash> hash() async {
    if (!_closed) throw StateError('not closed');
    await _ready;
    return Hash(await _bytes('hashFinish', {'id': await _id}));
  }
}

class _OsHmac extends Hmac {
  const _OsHmac(this.hashAlgorithm) : super.constructor();

  @override
  final HashAlgorithm hashAlgorithm;

  @override
  Future<Mac> calculateMac(
    List<int> bytes, {
    required SecretKey secretKey,
    List<int> nonce = const <int>[],
    List<int> aad = const <int>[],
  }) => throw UnsupportedError('HMAC is only used inside PBKDF2 and HKDF');
}

class _OsPbkdf2 extends Pbkdf2 {
  const _OsPbkdf2(this.macAlgorithm, this.iterations, this.bits)
    : super.constructor();

  @override
  final MacAlgorithm macAlgorithm;
  @override
  final int iterations;
  @override
  final int bits;

  @override
  Future<SecretKey> deriveKey({
    required SecretKey secretKey,
    required List<int> nonce,
  }) async => SecretKeyData(
    await _bytes('pbkdf2', {
      'password': Uint8List.fromList(await secretKey.extractBytes()),
      'salt': Uint8List.fromList(nonce),
      'iterations': iterations,
      'length': (bits + 7) ~/ 8,
    }),
  );
}

class _OsHkdf extends Hkdf {
  const _OsHkdf(this.hmac, this.outputLength) : super.constructor();

  @override
  final Hmac hmac;
  @override
  final int outputLength;

  @override
  Future<SecretKeyData> deriveKey({
    required SecretKey secretKey,
    List<int> nonce = const <int>[],
    List<int> info = const <int>[],
  }) async => SecretKeyData(
    await _bytes('hkdf', {
      'key': Uint8List.fromList(await secretKey.extractBytes()),
      'salt': Uint8List.fromList(nonce),
      'info': Uint8List.fromList(info),
      'length': outputLength,
    }),
  );
}
