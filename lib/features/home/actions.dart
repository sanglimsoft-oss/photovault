import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photovault_core/photovault_core.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/tr.dart';
import '../../data/session.dart';
import 'dialogs.dart';
import 'thumbnail.dart';

/// Picks photos and videos and adds them. Originals are touched only when
/// [deleteOriginals] is set, and only after each copy has been read back.
Future<void> importMedia(
  BuildContext context,
  WidgetRef ref,
  String? folder, {
  required bool deleteOriginals,
}) async {
  final session = ref.read(sessionProvider.notifier);
  final platform = ref.read(envProvider).platform;
  final vault = ref.read(sessionProvider).vault!;
  final korean = context.isKorean;
  try {
    final report = await session.guard(() async {
      final picked = await platform.pickMedia();
      if (picked.isEmpty || !context.mounted) return null;
      return withProgress(
        context,
        korean ? '가져오는 중' : 'Importing',
        (cancelled, progress) => vault.importAll(
          [
            for (final m in picked)
              ImportSource(
                ref: m.ref,
                name: m.name,
                isVideo: m.isVideo,
                materialize: () async =>
                    File(await platform.materialize(m.ref)),
              ),
          ],
          folder: folder,
          cancelled: cancelled,
          onProgress: progress,
          deleteOriginals: deleteOriginals ? platform.deleteOriginals : null,
          onImported: (item, plain) async {
            if (item.isVideo) return;
            final thumb = await makeThumbnail(await plain.readAsBytes());
            if (thumb != null) await vault.setThumbnail(item.id, thumb);
          },
        ),
      );
    });
    session.changed();
    if (report == null || !context.mounted) return;
    final lines = [
      korean ? '${report.added.length}개 가져옴' : '${report.added.length} added',
      if (report.duplicates > 0)
        korean
            ? '중복 ${report.duplicates}개는 건너뜀'
            : '${report.duplicates} already in the vault, skipped',
      if (report.cancelled)
        korean
            ? '취소했습니다. 원본은 지우지 않았습니다.'
            : 'Cancelled. No original was deleted.',
      if (report.failed.isNotEmpty)
        korean
            ? '${report.failed.length}개 실패(원본 유지)'
            : '${report.failed.length} failed (originals kept)',
      if (deleteOriginals)
        korean
            ? '원본 ${report.deleted}개 삭제, ${report.kept}개 유지'
            : '${report.deleted} originals deleted, ${report.kept} kept',
      if (deleteOriginals && report.kept > 0)
        korean
            ? '남은 원본은 사진 앱에서 확인해 직접 지워 주세요.'
            : 'Check the remaining originals in your gallery and remove them '
                  'there.',
    ];
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        content: Text(lines.join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(c.tr('OK', '확인')),
          ),
        ],
      ),
    );
  } on Exception {
    session.changed();
    if (context.mounted) {
      showMessage(
        context,
        korean
            ? '가져오지 못했습니다. 저장 공간을 확인해 주세요.'
            : 'Import failed. Check the free space.',
      );
    }
  }
}

/// Decrypts items into the temporary folder, each under its own name.
Future<List<String>> _plainCopies(
  Env env,
  Vault vault,
  List<String> ids,
) async {
  final paths = <String>[];
  for (final id in ids) {
    final folder = Directory('${env.tempDir.path}/$id');
    await folder.create(recursive: true);
    var name = vault.item(id)!.name.replaceAll(RegExp(r'[/\\]'), '_');
    if (name.startsWith('.')) name = '_$name';
    final file = File('${folder.path}/$name');
    await vault.decryptTo(id, file);
    paths.add(file.path);
  }
  return paths;
}

Future<void> shareItems(
  BuildContext context,
  WidgetRef ref,
  List<String> ids,
) async {
  final box = context.findRenderObject() as RenderBox?;
  final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
  final failed = context.tr('Could not share.', '공유하지 못했습니다.');
  final env = ref.read(envProvider);
  final vault = ref.read(sessionProvider).vault!;
  try {
    await ref.read(sessionProvider.notifier).guard(() async {
      final paths = await _plainCopies(env, vault, ids);
      await SharePlus.instance.share(
        ShareParams(
          files: [for (final p in paths) XFile(p)],
          sharePositionOrigin: origin,
        ),
      );
    });
  } on Exception {
    if (context.mounted) showMessage(context, failed);
  }
}

/// Saves each item through the system's file window, one after another.
Future<void> saveItems(
  BuildContext context,
  WidgetRef ref,
  List<String> ids,
) async {
  final korean = context.isKorean;
  final env = ref.read(envProvider);
  final vault = ref.read(sessionProvider).vault!;
  var saved = 0;
  try {
    await ref.read(sessionProvider.notifier).guard(() async {
      for (final id in ids) {
        final path = (await _plainCopies(env, vault, [id])).single;
        final ok = await env.platform.saveFile(
          path,
          path.substring(path.lastIndexOf('/') + 1),
        );
        await File(path).delete();
        if (!ok) break;
        saved++;
      }
    });
  } on Exception {
    // The count below tells how far it got.
  }
  if (context.mounted) {
    showMessage(
      context,
      korean
          ? '${ids.length}개 중 $saved개를 내보냈습니다.'
          : 'Exported $saved of ${ids.length}.',
    );
  }
}

Future<bool> deleteItems(
  BuildContext context,
  WidgetRef ref,
  List<String> ids,
) async {
  final ok = await confirm(
    context,
    context.tr(
      'Delete ${ids.length} from the vault? This cannot be undone.',
      '금고에서 ${ids.length}개를 삭제할까요? 되돌릴 수 없습니다.',
    ),
    context.tr('Delete', '삭제'),
  );
  if (!ok) return false;
  await ref.read(sessionProvider).vault!.delete(ids);
  ref.read(sessionProvider.notifier).changed();
  return true;
}
