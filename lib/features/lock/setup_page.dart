import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photovault_core/photovault_core.dart';

import '../../core/tr.dart';
import '../../data/session.dart';
import 'pin_field.dart';

class SetupPage extends ConsumerStatefulWidget {
  const SetupPage({super.key});

  @override
  ConsumerState<SetupPage> createState() => _SetupPageState();
}

class _SetupPageState extends ConsumerState<SetupPage> {
  final _pin = TextEditingController();
  final _again = TextEditingController();
  var _understood = false;
  var _working = false;
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final short = context.tr(
      'Use at least $minPinLength digits.',
      '숫자 $minPinLength자리 이상으로 정해 주세요.',
    );
    final differs = context.tr('The PINs do not match.', 'PIN이 서로 다릅니다.');
    final failed = context.tr('Could not create the vault.', '금고를 만들지 못했습니다.');
    final error = !isValidPin(_pin.text)
        ? short
        : _pin.text != _again.text
        ? differs
        : null;
    setState(() {
      _error = error;
      _working = error == null;
    });
    if (error != null) return;
    try {
      await ref.read(sessionProvider.notifier).create(_pin.text);
    } on Exception {
      if (mounted) {
        setState(() {
          _error = failed;
          _working = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.tr('Create a PIN', 'PIN 만들기'))),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            context.tr(
              'If you forget the PIN, your photos cannot be recovered. '
                  'Nobody can reset it. Uninstalling the app also deletes '
                  'them, so keep a backup.',
              'PIN을 잊으면 사진을 되찾을 수 없습니다. 누구도 초기화해 드릴 수 '
                  '없습니다. 앱을 삭제해도 사진이 지워지니 백업해 두세요.',
            ),
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 16),
          PinField(controller: _pin, label: context.tr('PIN', 'PIN')),
          PinField(
            controller: _again,
            label: context.tr('PIN again', 'PIN 다시 입력'),
            errorText: _error,
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(
              context.tr(
                'I understand it cannot be recovered',
                '복구할 수 없음을 이해했습니다',
              ),
            ),
            value: _understood,
            onChanged: (v) => setState(() => _understood = v ?? false),
          ),
          FilledButton(
            onPressed: _understood && !_working ? _create : null,
            child: Text(context.tr('Create vault', '금고 만들기')),
          ),
          if (_working) const LinearProgressIndicator(),
        ],
      ),
    ),
  );
}
