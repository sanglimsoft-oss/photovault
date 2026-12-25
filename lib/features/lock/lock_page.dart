import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_info.dart';
import '../../core/tr.dart';
import '../../data/session.dart';
import 'pin_field.dart';

class LockPage extends ConsumerStatefulWidget {
  const LockPage({super.key});

  @override
  ConsumerState<LockPage> createState() => _LockPageState();
}

class _LockPageState extends ConsumerState<LockPage> {
  final _pin = TextEditingController();
  var _working = false;
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_working) return;
    final session = ref.read(sessionProvider.notifier);
    final korean = context.isKorean;
    setState(() => _working = true);
    String? error;
    try {
      if (!await session.unlock(_pin.text)) {
        final wait = await session.lockout.remaining();
        error = wait > Duration.zero
            ? (korean
                  ? '${wait.inSeconds + 1}초 뒤에 다시 시도해 주세요.'
                  : 'Try again in ${wait.inSeconds + 1} seconds.')
            : (korean ? 'PIN이 맞지 않습니다.' : 'Wrong PIN.');
      }
    } on Exception {
      error = korean ? '금고를 열지 못했습니다.' : 'Could not open the vault.';
    }
    if (!mounted) return;
    _pin.clear();
    setState(() {
      _working = false;
      _error = error;
    });
  }

  Future<void> _biometrics() async {
    try {
      await ref
          .read(sessionProvider.notifier)
          .unlockWithBiometrics(
            context.tr('Unlock the vault', '금고 열기'),
            context.tr('Use PIN', 'PIN 사용'),
          );
    } on Exception {
      // The PIN field stays available.
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const Icon(Icons.lock_outline, size: 48),
              const SizedBox(height: 16),
              Text(
                context.tr(AppInfo.nameEn, AppInfo.nameKo),
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 24),
              PinField(
                controller: _pin,
                label: 'PIN',
                errorText: _error,
                autofocus: true,
                onSubmitted: (_) => _unlock(),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _working ? null : _unlock,
                child: Text(context.tr('Unlock', '열기')),
              ),
              if (ref.read(sessionProvider.notifier).biometricsEnabled)
                TextButton.icon(
                  onPressed: _biometrics,
                  icon: const Icon(Icons.fingerprint),
                  label: Text(context.tr('Use biometrics', '생체 인증 사용')),
                ),
              if (_working) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
    ),
  );
}
