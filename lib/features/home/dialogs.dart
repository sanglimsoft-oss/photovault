import 'package:flutter/material.dart';

import '../../core/tr.dart';

void showMessage(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Future<bool> confirm(BuildContext context, String title, String action) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: Text(title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(c.tr('Cancel', '취소')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<String?> askText(
  BuildContext context,
  String title, {
  String initial = '',
}) async {
  var text = initial;
  final result = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: TextFormField(
        initialValue: initial,
        autofocus: true,
        onChanged: (v) => text = v,
        onFieldSubmitted: (v) => Navigator.pop(c, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: Text(c.tr('Cancel', '취소')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(c, text),
          child: Text(c.tr('OK', '확인')),
        ),
      ],
    ),
  );
  final trimmed = result?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// Progress shown while [task] runs. The task polls `cancelled` between files.
Future<T> withProgress<T>(
  BuildContext context,
  String title,
  Future<T> Function(
    bool Function() cancelled,
    void Function(int done, int total) progress,
  )
  task,
) async {
  var cancel = false;
  final value = ValueNotifier<(int, int)>((0, 0));
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (c) => PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        title: Text(title),
        content: ValueListenableBuilder(
          valueListenable: value,
          builder: (_, (int, int) v, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: v.$2 == 0 ? null : v.$1 / v.$2),
              const SizedBox(height: 8),
              Text(v.$2 == 0 ? '' : '${v.$1} / ${v.$2}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => cancel = true,
            child: Text(c.tr('Cancel', '취소')),
          ),
        ],
      ),
    ),
  );
  navigator.push(route);
  try {
    return await task(() => cancel, (d, t) => value.value = (d, t));
  } finally {
    if (route.isActive) navigator.removeRoute(route);
  }
}
