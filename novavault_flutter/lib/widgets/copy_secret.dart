import 'package:flutter/material.dart';
import '../services/secret_clipboard.dart';

/// Copies a secret for 30 seconds, and says so when the clipboard was busy.
void copySecret(BuildContext context, String text) {
  final messages = ScaffoldMessenger.of(context);
  SecretClipboard.copy(text).catchError((_) {
    messages
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Not copied. Another program is using the clipboard. Try again')));
  });
}
