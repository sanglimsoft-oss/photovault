import 'package:flutter/services.dart';
import 'package:photovault_core/photovault_core.dart';

typedef PickedMedia = ({String ref, String name, bool isVideo});

/// What needs native code. See MainActivity.kt and AppDelegate.swift.
abstract class NativePlatform {
  /// The value kept in the device's secure storage. Null when there is none
  /// and [create] is false. It is never replaced once made.
  Future<Uint8List?> deviceSecret({required bool create});

  Future<List<PickedMedia>> pickMedia();

  /// Copies a picked item to a temporary file.
  Future<String> materialize(String ref);

  /// Removes originals that still match, through the system's confirmation.
  Future<Set<String>> deleteOriginals(List<VerifiedOriginal> originals);

  /// A temporary copy of a chosen file.
  Future<String?> pickFile();

  /// Saves a copy where the user chooses. False when cancelled.
  Future<bool> saveFile(String path, String name);

  Future<bool> biometricsAvailable();
  Future<bool> biometricsStore(Uint8List key, String title, String cancel);
  Future<Uint8List?> biometricsRead(String title, String cancel);
  Future<void> biometricsClear();
}

class ChannelPlatform implements NativePlatform {
  const ChannelPlatform();

  static const _channel = MethodChannel('app.photovault/native');

  @override
  Future<Uint8List?> deviceSecret({required bool create}) =>
      _channel.invokeMethod<Uint8List>('deviceSecret', {'create': create});

  @override
  Future<List<PickedMedia>> pickMedia() async {
    final list = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'pickMedia',
    );
    return [
      for (final m in list ?? const <Map<Object?, Object?>>[])
        (
          ref: m['ref']! as String,
          name: m['name']! as String,
          isVideo: m['video']! as bool,
        ),
    ];
  }

  @override
  Future<String> materialize(String ref) async =>
      (await _channel.invokeMethod<String>('materialize', {'ref': ref}))!;

  @override
  Future<Set<String>> deleteOriginals(List<VerifiedOriginal> originals) async {
    final deleted = await _channel.invokeListMethod<String>('deleteOriginals', {
      'items': [
        for (final o in originals)
          {'ref': o.ref, 'sha256': o.sha256, 'size': o.size},
      ],
    });
    return {...?deleted};
  }

  @override
  Future<String?> pickFile() => _channel.invokeMethod<String>('pickFile');

  @override
  Future<bool> saveFile(String path, String name) async =>
      await _channel.invokeMethod<bool>('saveFile', {
        'path': path,
        'name': name,
      }) ??
      false;

  @override
  Future<bool> biometricsAvailable() async =>
      await _channel.invokeMethod<bool>('bioAvailable') ?? false;

  @override
  Future<bool> biometricsStore(
    Uint8List key,
    String title,
    String cancel,
  ) async =>
      await _channel.invokeMethod<bool>('bioStore', {
        'key': key,
        'title': title,
        'cancel': cancel,
      }) ??
      false;

  @override
  Future<Uint8List?> biometricsRead(String title, String cancel) => _channel
      .invokeMethod<Uint8List>('bioRead', {'title': title, 'cancel': cancel});

  @override
  Future<void> biometricsClear() => _channel.invokeMethod<void>('bioClear');
}
