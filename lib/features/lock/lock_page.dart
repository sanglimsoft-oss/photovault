import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sanglimsoft_design/sanglimsoft_design.dart';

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

  /// The keypad types into the same field a hardware keyboard does.
  void _type(String digit) {
    if (_pin.text.length < maxPinDigits) _pin.text += digit;
  }

  void _erase() {
    final text = _pin.text;
    if (text.isNotEmpty) _pin.text = text.substring(0, text.length - 1);
  }

  Widget _key(String digit) =>
      TextButton(onPressed: () => _type(digit), child: Text(digit));

  @override
  Widget build(BuildContext context) => Scaffold(
    bottomNavigationBar: ref.read(sessionProvider.notifier).biometricsEnabled
        ? ActionDock(
            action: ActionDot(
              icon: Icons.fingerprint,
              tooltip: context.tr('Use biometrics', '생체 인증 사용'),
              onPressed: _biometrics,
            ),
            title: context.tr('Use biometrics', '생체 인증 사용'),
            onTap: _biometrics,
          )
        : null,
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(SlGap.l),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Column(
              children: [
                const Icon(Icons.lock_outline, size: 40),
                const SizedBox(height: SlGap.s),
                Text(
                  context.tr(AppInfo.nameEn, AppInfo.nameKo),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: SlGap.m),
                PinField(
                  controller: _pin,
                  label: 'PIN',
                  errorText: _error,
                  autofocus: true,
                  showKeyboard: false,
                  onSubmitted: (_) => _unlock(),
                ),
                const SizedBox(height: SlGap.s),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _working ? null : _unlock,
                    child: Text(context.tr('Unlock', '열기')),
                  ),
                ),
                if (_working) const LinearProgressIndicator(),
                const SizedBox(height: SlGap.s),
                for (final row in const ['123', '456', '789'])
                  Row(
                    children: [
                      for (final digit in row.split(''))
                        Expanded(child: _key(digit)),
                    ],
                  ),
                Row(
                  children: [
                    const Spacer(),
                    Expanded(child: _key('0')),
                    Expanded(
                      child: IconButton(
                        tooltip: context.tr('Erase', '지우기'),
                        icon: const Icon(Icons.backspace_outlined),
                        onPressed: _erase,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
