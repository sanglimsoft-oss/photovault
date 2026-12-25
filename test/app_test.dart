import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photovault/app.dart';
import 'package:photovault/data/platform.dart';
import 'package:photovault/data/session.dart';
import 'package:photovault_core/photovault_core.dart';
import 'package:sanglimsoft_design/sanglimsoft_design.dart';

class FakePlatform implements NativePlatform {
  @override
  Future<Uint8List?> deviceSecret({required bool create}) async =>
      Uint8List.fromList(List.filled(32, 3));
  @override
  Future<List<PickedMedia>> pickMedia() async => [];
  @override
  Future<String> materialize(String ref) => throw UnimplementedError();
  @override
  Future<Set<String>> deleteOriginals(List<VerifiedOriginal> originals) async =>
      {};
  @override
  Future<String?> pickFile() async => null;
  @override
  Future<bool> saveFile(String path, String name) async => false;
  @override
  Future<bool> biometricsAvailable() async => false;
  @override
  Future<bool> biometricsStore(Uint8List key, String t, String c) async =>
      false;
  @override
  Future<Uint8List?> biometricsRead(String title, String cancel) async => null;
  @override
  Future<void> biometricsClear() async {}
}

Future<R> _inline<R>(Future<R> Function() job) => job();

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('pvapp'));
  tearDown(() => root.deleteSync(recursive: true));

  // File access needs real time, outside the fake clock.
  // Pass [until] to wait for a widget; a busy machine needs more rounds.
  Future<void> settle(WidgetTester tester, {Finder? until}) async {
    // Each step of a chain of file operations needs one round.
    for (
      var i = 0;
      i < 60 || (i < 2000 && until?.evaluate().isEmpty == true);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final language in ['en', 'ko']) {
    testWidgets('create, lock and unlock on a small screen ($language)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            envProvider.overrideWithValue(
              Env(
                vaultDir: Directory('${root.path}/vault'),
                tempDir: Directory('${root.path}/tmp'),
                platform: FakePlatform(),
                iterations: 2,
                run: _inline,
              ),
            ),
          ],
          child: App(locale: Locale(language)),
        ),
      );
      await settle(tester);

      // No default PIN, and the loss warning comes first.
      expect(
        find.textContaining(
          language == 'ko' ? '되찾을 수 없습니다' : 'cannot be recovered',
        ),
        findsWidgets,
      );
      await tester.enterText(find.byType(TextField).first, '123456');
      await tester.enterText(find.byType(TextField).last, '123456');
      await tester.ensureVisible(find.byType(CheckboxListTile));
      await tester.tap(find.byType(CheckboxListTile));
      await tester.pump();
      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await settle(tester, until: find.byType(ActionDock));
      expect(find.byType(ActionDock), findsOneWidget);

      await tester.tap(find.byIcon(Icons.settings_outlined));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(BackButton));
      await settle(tester);

      await tester.tap(find.byIcon(Icons.lock_outline));
      await settle(tester);
      expect(find.byType(ActionDock), findsNothing);

      await tester.enterText(find.byType(TextField), '000000');
      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      final wrong = find.text(
        language == 'ko' ? 'PIN이 맞지 않습니다.' : 'Wrong PIN.',
      );
      await settle(tester, until: wrong);
      expect(wrong, findsOneWidget);

      await tester.enterText(find.byType(TextField), '123456');
      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await settle(tester, until: find.byType(ActionDock));
      expect(find.byType(ActionDock), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
