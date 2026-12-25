/// One encrypted file per item.
///
/// `PVB1 | wrapped data key | meta length | sealed meta | chunks`, where each
/// chunk is `length (top bit = last) | ciphertext | tag`. AES-256-GCM
/// throughout. The meta is inside the file so an item can be rebuilt without
/// the index.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

const blobMagic = [0x50, 0x56, 0x42, 0x31];
const nonceLength = 12;
const tagLength = 16;
const wrappedKeyLength = nonceLength + 32 + tagLength;
const defaultChunkSize = 256 * 1024;
const _maxChunk = 8 * 1024 * 1024;
const _finalBit = 0x80000000;

// A getter, so the platform's `Cryptography.instance` is always the one used.
AesGcm get _aes => AesGcm.with256bits();
final _random = Random.secure();

/// The data is damaged, truncated or was sealed with another key.
class CorruptData implements Exception {
  const CorruptData(this.message);
  final String message;
  @override
  String toString() => 'CorruptData: $message';
}

Uint8List randomBytes(int length) => Uint8List.fromList(
      List.generate(length, (_) => _random.nextInt(256)),
    );

String newId() =>
    randomBytes(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Ids become file names, so nothing else is accepted.
bool isValidId(String id) => RegExp(r'^[0-9a-f]{32}$').hasMatch(id);

/// `nonce | ciphertext | tag`.
Future<Uint8List> seal(List<int> key, List<int> data, String aad) async {
  final box = await _aes.encrypt(
    data,
    secretKey: SecretKey(key),
    nonce: randomBytes(nonceLength),
    aad: utf8.encode(aad),
  );
  return (BytesBuilder(copy: false)
        ..add(box.nonce)
        ..add(box.cipherText)
        ..add(box.mac.bytes))
      .takeBytes();
}

Future<Uint8List> unseal(List<int> key, Uint8List sealed, String aad) async {
  if (sealed.length < nonceLength + tagLength) {
    throw const CorruptData('too short');
  }
  final end = sealed.length - tagLength;
  try {
    return Uint8List.fromList(
      await _aes.decrypt(
        SecretBox(
          Uint8List.sublistView(sealed, nonceLength, end),
          nonce: Uint8List.sublistView(sealed, 0, nonceLength),
          mac: Mac(Uint8List.sublistView(sealed, end)),
        ),
        secretKey: SecretKey(key),
        aad: utf8.encode(aad),
      ),
    );
  } on SecretBoxAuthenticationError {
    throw const CorruptData('authentication failed');
  }
}

/// A hash sink that works outside Dart implements this, so a large file is not
/// read faster than it can be hashed.
abstract interface class AwaitableSink {
  Future<void> get ready;
}

/// What a file contains, measured over its plain bytes.
typedef Digest = ({String sha256, int size});

Future<Digest> digestFile(File file) async {
  final sink = Sha256().newHashSink();
  var size = 0;
  await for (final part in file.openRead()) {
    sink.add(part);
    size += part.length;
    if (sink case final AwaitableSink s) await s.ready;
  }
  sink.close();
  return (sha256: base64Encode((await sink.hash()).bytes), size: size);
}

class BlobMeta {
  const BlobMeta({
    required this.name,
    required this.isVideo,
    required this.added,
    required this.size,
    required this.sha256,
  });

  factory BlobMeta.fromJson(Map<String, dynamic> j) => BlobMeta(
        name: j['name'] as String,
        isVideo: j['video'] as bool,
        added: j['added'] as int,
        size: j['size'] as int,
        sha256: j['sha256'] as String,
      );

  final String name;
  final bool isVideo;

  /// Milliseconds since the epoch.
  final int added;
  final int size;
  final String sha256;

  Map<String, dynamic> toJson() => {
        'name': name,
        'video': isVideo,
        'added': added,
        'size': size,
        'sha256': sha256,
      };
}

Uint8List asBytes(List<int> bytes) =>
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes);

Uint8List u32(int v) => (ByteData(4)..setUint32(0, v)).buffer.asUint8List();

Uint8List u64(int v) => (ByteData(8)..setUint64(0, v)).buffer.asUint8List();

Future<Uint8List> readExactly(RandomAccessFile file, int length) async {
  final bytes = await file.read(length);
  if (bytes.length != length) throw const CorruptData('truncated');
  return bytes;
}

Future<int> readU32(RandomAccessFile file) async =>
    ByteData.sublistView(await readExactly(file, 4)).getUint32(0);

Uint8List _chunkNonce(int index) =>
    Uint8List(nonceLength)..setRange(4, nonceLength, u64(index));

List<int> _chunkAad(String id, int index, bool last) => [
      ...utf8.encode(id),
      ...u64(index),
      last ? 1 : 0,
    ];

/// Encrypts [source] into [target] one chunk at a time.
Future<void> writeBlob({
  required List<int> masterKey,
  required String id,
  required BlobMeta meta,
  required File source,
  required File target,
  int chunkSize = defaultChunkSize,
}) async {
  final dataKey = randomBytes(32);
  final sealedMeta = await seal(
    dataKey,
    utf8.encode(jsonEncode(meta.toJson())),
    'meta:$id',
  );
  final input = await source.open();
  RandomAccessFile? output;
  try {
    output = await target.open(mode: FileMode.write);
    await output.writeFrom(blobMagic);
    await output.writeFrom(await seal(masterKey, dataKey, 'key:$id'));
    await output.writeFrom(u32(sealedMeta.length));
    await output.writeFrom(sealedMeta);
    final length = await input.length();
    var done = 0;
    var index = 0;
    var last = false;
    while (!last) {
      final plain = await input.read(min(chunkSize, length - done));
      if (plain.isEmpty && done < length) {
        throw const CorruptData('source changed while reading');
      }
      done += plain.length;
      last = done >= length;
      final box = await _aes.encrypt(
        plain,
        secretKey: SecretKey(dataKey),
        nonce: _chunkNonce(index),
        aad: _chunkAad(id, index, last),
      );
      await output.writeFrom(u32(plain.length | (last ? _finalBit : 0)));
      await output.writeFrom(box.cipherText);
      await output.writeFrom(box.mac.bytes);
      index++;
    }
    await output.flush();
  } finally {
    await input.close();
    await output?.close();
  }
}

Future<({Uint8List dataKey, BlobMeta meta})> _readHeader(
  RandomAccessFile file,
  List<int> masterKey,
  String id,
) async {
  final magic = await readExactly(file, blobMagic.length);
  if (magic.join() != blobMagic.join()) {
    throw const CorruptData('not a vault file');
  }
  final dataKey = await unseal(
    masterKey,
    await readExactly(file, wrappedKeyLength),
    'key:$id',
  );
  final length = await readU32(file);
  if (length > 64 * 1024) throw const CorruptData('bad meta length');
  final meta =
      await unseal(dataKey, await readExactly(file, length), 'meta:$id');
  return (
    dataKey: dataKey,
    meta: BlobMeta.fromJson(
      jsonDecode(utf8.decode(meta)) as Map<String, dynamic>,
    ),
  );
}

Future<BlobMeta> readBlobMeta(List<int> masterKey, String id, File file) async {
  final input = await file.open();
  try {
    return (await _readHeader(input, masterKey, id)).meta;
  } finally {
    await input.close();
  }
}

/// Decrypts the whole file, handing each chunk to [onData], and checks that
/// the result is exactly what the meta describes. Throws [CorruptData].
Future<BlobMeta> readBlob(
  List<int> masterKey,
  String id,
  File file, [
  Future<void> Function(List<int> plain)? onData,
]) async {
  final input = await file.open();
  try {
    final header = await _readHeader(input, masterKey, id);
    final hash = Sha256().newHashSink();
    var size = 0;
    var index = 0;
    var last = false;
    while (!last) {
      final word = await readU32(input);
      last = word & _finalBit != 0;
      final length = word & ~_finalBit;
      if (length > _maxChunk) throw const CorruptData('bad chunk length');
      final cipher = await readExactly(input, length);
      final tag = await readExactly(input, tagLength);
      final List<int> plain;
      try {
        plain = await _aes.decrypt(
          SecretBox(cipher, nonce: _chunkNonce(index), mac: Mac(tag)),
          secretKey: SecretKey(header.dataKey),
          aad: _chunkAad(id, index, last),
        );
      } on SecretBoxAuthenticationError {
        throw const CorruptData('authentication failed');
      }
      hash.add(plain);
      if (hash case final AwaitableSink s) await s.ready;
      size += plain.length;
      await onData?.call(plain);
      index++;
    }
    if (await input.position() != await input.length()) {
      throw const CorruptData('trailing data');
    }
    hash.close();
    if (size != header.meta.size ||
        base64Encode((await hash.hash()).bytes) != header.meta.sha256) {
      throw const CorruptData('content does not match');
    }
    return header.meta;
  } finally {
    await input.close();
  }
}

/// Copies the [length] byte blob at the current position of [input] to
/// [output], wrapping its data key with [toKey] instead of [fromKey]. The
/// encrypted content is copied unchanged.
Future<void> rewrapBlob({
  required RandomAccessFile input,
  required int length,
  required RandomAccessFile output,
  required List<int> fromKey,
  required List<int> toKey,
  required String id,
}) async {
  final head = blobMagic.length + wrappedKeyLength;
  if (length < head) throw const CorruptData('truncated');
  final magic = await readExactly(input, blobMagic.length);
  if (magic.join() != blobMagic.join()) {
    throw const CorruptData('not a vault file');
  }
  final dataKey = await unseal(
    fromKey,
    await readExactly(input, wrappedKeyLength),
    'key:$id',
  );
  await output.writeFrom(magic);
  await output.writeFrom(await seal(toKey, dataKey, 'key:$id'));
  var left = length - head;
  while (left > 0) {
    final part = await readExactly(input, min(left, defaultChunkSize));
    await output.writeFrom(part);
    left -= part.length;
  }
}
