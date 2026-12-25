import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photovault_core/photovault_core.dart';

import '../features/home/thumbnail.dart';
import 'os_crypto.dart';
import 'platform.dart';

class Env {
  const Env({
    required this.vaultDir,
    required this.tempDir,
    required this.platform,
    this.iterations = pinIterations,
    this.run = isolateRunner,
  });

  final Directory vaultDir;

  /// Plain copies live here only while they are needed.
  final Directory tempDir;
  final NativePlatform platform;
  final int iterations;
  final Runner run;
}

Future<R> isolateRunner<R>(Future<R> Function() job) =>
    Isolate.run(_withOsCryptography(RootIsolateToken.instance!, job));

// A new isolate starts with the Dart implementations and no platform channels.
Future<R> Function() _withOsCryptography<R>(
  RootIsolateToken token,
  Future<R> Function() job,
) => () {
  BackgroundIsolateBinaryMessenger.ensureInitialized(token);
  useOsCryptography();
  return job();
};

final envProvider = Provider<Env>((_) => throw UnimplementedError());

enum Stage { loading, setup, locked, open, damaged }

class SessionState {
  const SessionState(this.stage, {this.vault, this.revision = 0});

  final Stage stage;
  final Vault? vault;

  /// Raised after the vault's content changes, so screens rebuild.
  final int revision;
}

final sessionProvider = NotifierProvider<Session, SessionState>(Session.new);

Future<Uint8List?> Function() _unlockJob(
  String dir,
  int iterations,
  String pin,
  Uint8List secret,
) =>
    () => Keyring(Directory(dir), iterations: iterations).unlock(pin, secret);

Future<Uint8List> Function() _createJob(
  String dir,
  int iterations,
  String pin,
  Uint8List secret,
) =>
    () => Keyring(Directory(dir), iterations: iterations).create(pin, secret);

Future<void> Function() _changeJob(
  String dir,
  int iterations,
  Uint8List master,
  String pin,
  Uint8List secret,
) =>
    () => Keyring(
      Directory(dir),
      iterations: iterations,
    ).changePin(master, pin, secret);

class Session extends Notifier<SessionState> {
  Env get _env => ref.read(envProvider);
  Keyring get _ring => Keyring(_env.vaultDir, iterations: _env.iterations);
  Lockout get lockout => Lockout(File('${_env.vaultDir.path}/attempts.json'));
  File get _biometricsFlag => File('${_env.vaultDir.path}/biometrics.on');

  Uint8List? _key;
  int _busy = 0;

  @override
  SessionState build() {
    unawaited(_start());
    return const SessionState(Stage.loading);
  }

  Future<void> _start() async {
    final exists = await _ring.exists();
    state = SessionState(exists ? Stage.locked : Stage.setup);
  }

  Future<void> create(String pin) async {
    await _env.platform.biometricsClear();
    final secret = (await _env.platform.deviceSecret(create: true))!;
    await _env.vaultDir.create(recursive: true);
    final key = await _env.run(
      _createJob(_env.vaultDir.path, _env.iterations, pin, secret),
    );
    await _open(key);
  }

  /// The master key when the PIN is right. Counts towards the waiting time.
  Future<Uint8List?> _check(String pin) async {
    if (await lockout.remaining() > Duration.zero) return null;
    final secret = await _env.platform.deviceSecret(create: false);
    if (secret == null) throw const VaultDamaged('device secret is missing');
    await lockout.attempt();
    final key = await _env.run(
      _unlockJob(_env.vaultDir.path, _env.iterations, pin, secret),
    );
    if (key != null) await lockout.success();
    return key;
  }

  Future<bool> unlock(String pin) async {
    try {
      final key = await _check(pin);
      if (key == null) return false;
      await _open(key);
      return true;
    } on VaultDamaged {
      state = const SessionState(Stage.damaged);
      return false;
    }
  }

  Future<bool> changePin(String current, String next) async {
    final key = await _check(current);
    if (key == null) return false;
    final secret = (await _env.platform.deviceSecret(create: false))!;
    await _env.run(
      _changeJob(_env.vaultDir.path, _env.iterations, key, next, secret),
    );
    return true;
  }

  Future<void> _open(Uint8List key) async {
    final vault = await Vault.open(_env.vaultDir, key, run: _env.run);
    await _env.tempDir.create(recursive: true);
    _key = key;
    state = SessionState(Stage.open, vault: vault);
  }

  bool get biometricsEnabled => _biometricsFlag.existsSync();

  Future<bool> setBiometrics(bool on, String title, String cancel) async {
    if (!on) {
      if (await _biometricsFlag.exists()) await _biometricsFlag.delete();
      await _env.platform.biometricsClear();
      changed();
      return true;
    }
    final stored = await guard(
      () => _env.platform.biometricsStore(_key!, title, cancel),
    );
    if (stored) await _biometricsFlag.writeAsString('1');
    changed();
    return stored;
  }

  Future<void> unlockWithBiometrics(String title, String cancel) async {
    if (!biometricsEnabled || await lockout.remaining() > Duration.zero) return;
    final key = await guard(() => _env.platform.biometricsRead(title, cancel));
    if (key != null && await _ring.matches(key)) await _open(key);
  }

  void changed() => state = SessionState(
    state.stage,
    vault: state.vault,
    revision: state.revision + 1,
  );

  /// Keeps the vault open while a system window covers the app, or while files
  /// are being moved.
  Future<T> guard<T>(Future<T> Function() task) async {
    _busy++;
    try {
      return await task();
    } finally {
      _busy--;
      if (_busy == 0 && _away) {
        // A system window reports its result just before the app is back.
        Timer(const Duration(seconds: 1), () {
          if (_away) lock();
        });
      }
    }
  }

  bool get _away {
    final life = WidgetsBinding.instance.lifecycleState;
    return life != null && life != AppLifecycleState.resumed;
  }

  void lock() {
    if (_busy > 0 || state.stage != Stage.open) return;
    _key = null;
    forgetThumbnails(state.vault!);
    state = const SessionState(Stage.locked);
    final temp = _env.tempDir;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  }
}
