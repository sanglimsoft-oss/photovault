import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The longest PIN a field accepts.
const maxPinDigits = 32;

class PinField extends StatelessWidget {
  const PinField({
    super.key,
    required this.controller,
    required this.label,
    this.errorText,
    this.autofocus = false,
    this.onSubmitted,
    this.showKeyboard = true,
  });

  final TextEditingController controller;
  final String label;
  final String? errorText;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  /// False where the screen has its own keypad.
  final bool showKeyboard;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    autofocus: autofocus,
    obscureText: true,
    enableSuggestions: false,
    autocorrect: false,
    keyboardType: showKeyboard ? TextInputType.number : TextInputType.none,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(maxPinDigits),
    ],
    decoration: InputDecoration(
      labelText: label,
      errorText: errorText,
      errorMaxLines: 3,
    ),
    onSubmitted: onSubmitted,
  );
}
