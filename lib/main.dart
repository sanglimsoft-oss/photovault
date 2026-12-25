import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'data/os_crypto.dart';
import 'data/platform.dart';
import 'data/session.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  useOsCryptography();
  final support = await getApplicationSupportDirectory();
  final cache = await getTemporaryDirectory();
  // Plain copies left by a previous run.
  for (final name in ['pv', 'share_plus']) {
    final left = Directory('${cache.path}/$name');
    if (await left.exists()) await left.delete(recursive: true);
  }
  runApp(
    ProviderScope(
      overrides: [
        envProvider.overrideWithValue(
          Env(
            vaultDir: Directory('${support.path}/vault'),
            tempDir: Directory('${cache.path}/pv'),
            platform: const ChannelPlatform(),
          ),
        ),
      ],
      child: const App(),
    ),
  );
}
