import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photovault_core/photovault_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_info.dart';
import '../../core/tr.dart';
import '../../data/session.dart';
import '../home/dialogs.dart';
import '../lock/pin_field.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final Future<bool> _canUseBiometrics = ref
      .read(envProvider)
      .platform
      .biometricsAvailable()
      .catchError((Object _) => false);

  Session get _session => ref.read(sessionProvider.notifier);

  Future<void> _setBiometrics(bool on) async {
    final failed = context.tr('Could not turn it on.', '켜지 못했습니다.');
    var ok = false;
    try {
      ok = await _session.setBiometrics(
        on,
        context.tr('Turn on biometric unlock', '생체 인증 켜기'),
        context.tr('Cancel', '취소'),
      );
    } on Exception {
      ok = false;
    }
    if (!ok && mounted) showMessage(context, failed);
  }

  Future<void> _changePin() async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => const _ChangePinDialog(),
    );
    if (changed == true && mounted) {
      showMessage(context, context.tr('PIN changed.', 'PIN을 바꿨습니다.'));
    }
  }

  Future<void> _exportBackup() async {
    final korean = context.isKorean;
    final password = await showDialog<String>(
      context: context,
      builder: (_) => const _PasswordDialog(create: true),
    );
    if (password == null || !mounted) return;
    final env = ref.read(envProvider);
    final vault = ref.read(sessionProvider).vault!;
    final date = Vault.dateText(DateTime.now().millisecondsSinceEpoch);
    final file = File('${env.tempDir.path}/photovault-$date.pvbackup');
    String? message;
    try {
      await _session.guard(() async {
        await env.tempDir.create(recursive: true);
        if (!mounted) return;
        final damaged = await withProgress(
          context,
          korean ? '백업 만드는 중' : 'Making the backup',
          (cancelled, progress) => vault.exportBackup(
            file,
            password,
            iterations: env.iterations,
            cancelled: cancelled,
            onProgress: progress,
          ),
        );
        if (!await env.platform.saveFile(
          file.path,
          file.uri.pathSegments.last,
        )) {
          message = korean ? '저장을 취소했습니다.' : 'Saving was cancelled.';
          return;
        }
        message = damaged == 0
            ? (korean ? '백업을 저장했습니다.' : 'Backup saved.')
            : (korean
                  ? '백업을 저장했지만 손상된 $damaged개는 담지 못했습니다.'
                  : 'Backup saved, but $damaged damaged items are not in it.');
      });
    } on Cancelled {
      message = korean ? '취소했습니다.' : 'Cancelled.';
    } on Exception {
      message = korean
          ? '백업하지 못했습니다. 저장 공간을 확인해 주세요.'
          : 'Backup failed. Check the free space.';
    } finally {
      if (await file.exists()) await file.delete();
    }
    if (mounted && message != null) showMessage(context, message!);
  }

  Future<void> _importBackup() async {
    final korean = context.isKorean;
    final env = ref.read(envProvider);
    final vault = ref.read(sessionProvider).vault!;
    String? message;
    try {
      await _session.guard(() async {
        final path = await env.platform.pickFile();
        if (path == null || !mounted) return;
        final file = File(path);
        try {
          final password = await showDialog<String>(
            context: context,
            builder: (_) => const _PasswordDialog(create: false),
          );
          if (password == null || !mounted) return;
          final report = await withProgress(
            context,
            korean ? '백업 가져오는 중' : 'Restoring',
            (cancelled, progress) => vault.importBackup(
              file,
              password,
              cancelled: cancelled,
              onProgress: progress,
            ),
          );
          message = korean
              ? '${report.restored}개 복원, ${report.skipped}개는 이미 있음, '
                    '${report.failed}개 실패'
              : '${report.restored} restored, ${report.skipped} already here, '
                    '${report.failed} failed';
        } finally {
          await file.delete();
        }
      });
    } on WrongPassword {
      message = korean ? '비밀번호가 맞지 않습니다.' : 'Wrong password.';
    } on Cancelled {
      message = korean ? '취소했습니다.' : 'Cancelled.';
    } on Exception {
      message = korean ? '백업을 읽지 못했습니다.' : 'The backup could not be read.';
    }
    _session.changed();
    if (mounted && message != null) showMessage(context, message!);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(sessionProvider);
    final name = context.tr(AppInfo.nameEn, AppInfo.nameKo);
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('Settings', '설정'))),
      body: ListView(
        children: [
          FutureBuilder(
            future: _canUseBiometrics,
            builder: (context, snapshot) => SwitchListTile(
              title: Text(context.tr('Biometric unlock', '생체 인증으로 열기')),
              value: _session.biometricsEnabled,
              onChanged: snapshot.data == true ? _setBiometrics : null,
            ),
          ),
          ListTile(
            title: Text(context.tr('Change PIN', 'PIN 바꾸기')),
            onTap: _changePin,
          ),
          ListTile(
            title: Text(context.tr('Export backup', '백업 내보내기')),
            subtitle: Text(
              context.tr(
                'One encrypted file with its own password',
                '별도 비밀번호를 건 암호화 파일 하나',
              ),
            ),
            onTap: _exportBackup,
          ),
          ListTile(
            title: Text(context.tr('Import backup', '백업 가져오기')),
            onTap: _importBackup,
          ),
          ListTile(
            title: Text(
              context.tr(
                'Uninstalling the app deletes the vault. It is not part of '
                    'your device backup.',
                '앱을 삭제하면 금고의 사진도 지워집니다. 기기 자동 백업에는 '
                    '포함되지 않습니다.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const Divider(),
          ListTile(
            title: Text(context.tr('Source code', '소스 코드')),
            subtitle: const Text(AppInfo.sourceUrl),
            onTap: () => _open(Uri.parse(AppInfo.sourceUrl)),
          ),
          ListTile(
            title: Text(context.tr('More open-source apps', '다른 오픈소스 앱')),
            subtitle: const Text(AppInfo.organizationUrl),
            onTap: () => _open(Uri.parse(AppInfo.organizationUrl)),
          ),
          ListTile(
            title: Text(context.tr('Contact', '문의')),
            subtitle: const Text(AppInfo.supportEmail),
            onTap: () => _open(
              Uri(
                scheme: 'mailto',
                path: AppInfo.supportEmail,
                query: 'subject=${Uri.encodeComponent(name)}',
              ),
            ),
          ),
          ListTile(
            title: Text(context.tr('Open-source licenses', '오픈소스 라이선스')),
            onTap: () =>
                showLicensePage(context: context, applicationName: name),
          ),
        ],
      ),
    );
  }

  Future<void> _open(Uri uri) async {
    final messenger = ScaffoldMessenger.of(context);
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Exception {
      opened = false;
    }
    if (!opened) {
      messenger.showSnackBar(
        SnackBar(content: Text(uri.scheme == 'mailto' ? uri.path : '$uri')),
      );
    }
  }
}

class _ChangePinDialog extends ConsumerStatefulWidget {
  const _ChangePinDialog();

  @override
  ConsumerState<_ChangePinDialog> createState() => _ChangePinDialogState();
}

class _ChangePinDialogState extends ConsumerState<_ChangePinDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  var _working = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final korean = context.isKorean;
    final session = ref.read(sessionProvider.notifier);
    if (!isValidPin(_next.text) || _next.text != _again.text) {
      setState(
        () => _error = korean
            ? '새 PIN은 $minPinLength자리 이상이고 두 번 같아야 합니다.'
            : 'The new PIN needs $minPinLength digits, typed the same twice.',
      );
      return;
    }
    setState(() => _working = true);
    String? error;
    try {
      // The vault stays open while the key file is rewritten.
      if (!await session.guard(
        () => session.changePin(_current.text, _next.text),
      )) {
        final wait = await session.lockout.remaining();
        error = wait > Duration.zero
            ? (korean
                  ? '${wait.inSeconds + 1}초 뒤에 다시 시도해 주세요.'
                  : 'Try again in ${wait.inSeconds + 1} seconds.')
            : (korean ? '현재 PIN이 맞지 않습니다.' : 'The current PIN is wrong.');
      }
    } on Exception {
      error = korean ? 'PIN을 바꾸지 못했습니다.' : 'Could not change the PIN.';
    }
    if (!mounted) return;
    if (error == null) return Navigator.pop(context, true);
    setState(() {
      _working = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.tr('Change PIN', 'PIN 바꾸기')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PinField(
          controller: _current,
          label: context.tr('Current PIN', '현재 PIN'),
        ),
        PinField(controller: _next, label: context.tr('New PIN', '새 PIN')),
        PinField(
          controller: _again,
          label: context.tr('New PIN again', '새 PIN 다시'),
          errorText: _error,
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _working ? null : () => Navigator.pop(context),
        child: Text(context.tr('Cancel', '취소')),
      ),
      FilledButton(
        onPressed: _working ? null : _submit,
        child: Text(context.tr('Change', '바꾸기')),
      ),
    ],
  );
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.create});

  final bool create;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  var _password = '';
  var _again = '';
  String? _error;

  void _submit() {
    if (widget.create &&
        (_password.length < minBackupPasswordLength || _password != _again)) {
      setState(
        () => _error = context.tr(
          'Use $minBackupPasswordLength characters or more, typed the same '
              'twice.',
          '$minBackupPasswordLength자 이상으로, 두 번 같게 입력해 주세요.',
        ),
      );
      return;
    }
    Navigator.pop(context, _password);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.tr('Backup password', '백업 비밀번호')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.create)
          Text(
            context.tr(
              'Anyone with the file and this password can open it. It cannot '
                  'be recovered. Use a long one.',
              '파일과 이 비밀번호가 있으면 누구나 열 수 있습니다. 잊으면 되찾을 수 '
                  '없습니다. 길게 정해 주세요.',
            ),
          ),
        TextField(
          autofocus: true,
          obscureText: true,
          decoration: InputDecoration(
            labelText: context.tr('Password', '비밀번호'),
            errorText: widget.create ? null : _error,
          ),
          onChanged: (v) => _password = v,
        ),
        if (widget.create)
          TextField(
            obscureText: true,
            decoration: InputDecoration(
              labelText: context.tr('Password again', '비밀번호 다시'),
              errorText: _error,
              errorMaxLines: 3,
            ),
            onChanged: (v) => _again = v,
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel', '취소')),
      ),
      FilledButton(onPressed: _submit, child: Text(context.tr('OK', '확인'))),
    ],
  );
}
