import 'dart:io';

import 'package:photovault_core/photovault_core.dart';
import 'package:test/test.dart';

void main() {
  test('the same bytes are added once', () async {
    final root = await Directory.systemTemp.createTemp('pv');
    addTearDown(() => root.delete(recursive: true));
    final dir = Directory('${root.path}/vault');
    final key = await Keyring(dir, iterations: 2)
        .create('123456', List<int>.filled(32, 7));
    final vault = await Vault.open(dir, key, chunkSize: 16);
    ImportSource source(String name) => ImportSource(
          ref: name,
          name: name,
          isVideo: false,
          materialize: () => File('${root.path}/$name')
              .writeAsBytes(List<int>.generate(100, (i) => i), flush: true),
        );
    final asked = <String>[];

    final first = await vault.importAll([source('a'), source('b')]);
    expect(first.added, hasLength(1));
    expect(first.duplicates, 1);

    final again = await vault.importAll(
      [source('c')],
      deleteOriginals: (originals) async {
        asked.addAll(originals.map((o) => o.ref));
        return asked.toSet();
      },
    );
    expect(again.added, isEmpty);
    expect(again.duplicates, 1);
    expect(asked, ['c']);
    expect(vault.length, 1);
  });
}
