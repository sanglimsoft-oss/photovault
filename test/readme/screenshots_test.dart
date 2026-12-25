// Walks through the main screens with made-up data. To save them for the README:
// SHOTS=1 flutter test test/readme
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photovault/app.dart';
import 'package:photovault/data/platform.dart';
import 'package:photovault/data/session.dart';
import 'package:photovault/features/home/thumbnail.dart';
import 'package:photovault_core/photovault_core.dart';
import 'package:sanglimsoft_design/sanglimsoft_design.dart';

import 'shot.dart';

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

/// A landscape drawn in code, so no real photo is needed.
Future<Uint8List> _landscape(int i) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final hue = (i * 47.0 + 190) % 360;
  Color tone(double light) => HSLColor.fromAHSL(1, hue, 0.45, light).toColor();
  canvas.drawColor(tone(0.7), BlendMode.src);
  canvas.drawCircle(
    Offset(80 + i * 37 % 260, 100),
    38,
    Paint()..color = const Color(0xFFFFF1C9),
  );
  for (var layer = 0; layer < 3; layer++) {
    final top = 190.0 + layer * 55;
    canvas.drawPath(
      Path()
        ..moveTo(0, top + 40)
        ..quadraticBezierTo(90 + i * 29 % 140, top - 70, 240, top + 20)
        ..quadraticBezierTo(320, top + 60 - i * 13 % 90, 400, top)
        ..lineTo(400, 400)
        ..lineTo(0, 400),
      Paint()..color = tone(0.45 - layer * 0.12),
    );
  }
  final image = await recorder.endRecording().toImage(400, 400);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}

void main() {
  late Directory root;
  setUpAll(loadShotFonts);
  setUp(() => root = Directory.systemTemp.createTempSync('pvshot'));
  tearDown(() => root.deleteSync(recursive: true));

  // File access needs real time, outside the fake clock.
  Future<void> settle(WidgetTester tester, {Finder? until}) async {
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

  testWidgets('screenshots', (tester) async {
    usePhone(tester);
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
        child: const App(locale: Locale('en')),
      ),
    );
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, '123456');
    await tester.enterText(find.byType(TextField).last, '123456');
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.ensureVisible(find.byType(FilledButton));
    await tester.tap(find.byType(FilledButton));
    await settle(tester, until: find.byType(ActionDock));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ActionDock)),
    );
    final vault = container.read(sessionProvider).vault!;
    // The vault lives in the fake clock, so its work needs frames in between.
    var added = false;
    Future<void> addPhotos() async {
      final sources = <ImportSource>[];
      for (var i = 0; i < 12; i++) {
        final file = File('${root.path}/photo$i.png');
        await file.writeAsBytes(await _landscape(i));
        sources.add(
          ImportSource(
            ref: '$i',
            name: 'trip-${i + 1}.png',
            isVideo: false,
            materialize: () async => file,
          ),
        );
      }
      await vault.importAll(
        sources,
        onImported: (item, plain) async {
          final thumb = await makeThumbnail(await plain.readAsBytes());
          if (thumb != null) await vault.setThumbnail(item.id, thumb);
        },
      );
      added = true;
    }

    unawaited(addPhotos());
    for (var i = 0; i < 100 && !added; i++) {
      await settle(tester);
    }
    expect(added, isTrue);
    container.read(sessionProvider.notifier).changed();
    await settle(tester);
    await saveShot(tester, 'home');

    await tester.tap(find.byTooltip('Settings'));
    await settle(tester);
    await saveShot(tester, 'settings');

    await tester.tap(find.byType(BackButton));
    await settle(tester);
    await tester.tap(find.byIcon(Icons.lock_outline));
    await settle(tester);
    await saveShot(tester, 'lock');
  });
}
