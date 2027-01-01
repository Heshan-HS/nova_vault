import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'vault_service.dart';

/// Locks the vault when nobody has used the app for a while, also while the app is in the
/// background or the PC sleeps.
class AutoLock extends ChangeNotifier {
  AutoLock({VaultService? vault, DateTime Function()? now})
      : _vault = vault ?? VaultService(),
        _now = now ?? DateTime.now;
  static final instance = AutoLock();

  /// Minutes to choose from. 0 means never.
  static const choices = [1, 5, 15, 30, 60, 0];
  static const _name = 'nv_auto_lock_minutes';

  final VaultService _vault;
  final DateTime Function() _now;
  late DateTime _used = _now();
  Timer? _timer;
  String? _typed;
  bool _open = false;

  int _minutes = 5;
  int get minutes => _minutes;

  Future<void> start() async {
    final saved = (await SharedPreferences.getInstance()).getInt(_name);
    _minutes = choices.contains(saved) ? saved! : 5;
    _open = false;
    _vault.removeListener(_vaultChanged);
    _vault.addListener(_vaultChanged);
    _vaultChanged();
    notifyListeners();
  }

  void stop() {
    _vault.removeListener(_vaultChanged);
    _timer?.cancel();
  }

  Future<void> setMinutes(int value) async {
    _minutes = value;
    _begin();
    notifyListeners();
    await (await SharedPreferences.getInstance()).setInt(_name, value);
  }

  // The recovery code is shown once, and writing it down takes time.
  bool get _canLock =>
      _minutes > 0 && _vault.lockEnabled && !_vault.isLocked && _vault.recoveryCodeToShow == null;

  /// The time starts when the vault opens, or when the lock is turned on.
  void _vaultChanged() {
    final open = _canLock;
    if (open == _open) return;
    _open = open;
    _begin();
  }

  void _begin() {
    _used = _now();
    _typed = _textBeingTyped();
    _timer?.cancel();
    if (_canLock) _timer = Timer(Duration(minutes: _minutes), check);
  }

  @visibleForTesting
  static VoidCallback? onUse;

  /// Someone touched the screen, the mouse or the keyboard.
  void used() {
    onUse?.call();
    // The touch that wakes the app must not save it from the lock.
    if (!check()) _used = _now();
  }

  /// Locks when the time is over. True when it did.
  bool check() {
    if (!_canLock) return false;
    final now = _now(), limit = Duration(minutes: _minutes);
    // A phone's keyboard is another app, so its keys show only as new text.
    final typed = _textBeingTyped();
    if (now.isBefore(_used) || (typed != _typed && now.difference(_used) < limit * 2)) _used = now;
    _typed = typed;
    final left = limit - now.difference(_used);
    if (left > Duration.zero) {
      _timer?.cancel();
      _timer = Timer(left, check);
      return false;
    }
    _timer?.cancel();
    _vault.lock();
    return true;
  }

  static String? _textBeingTyped() => FocusManager.instance.primaryFocus?.context
      ?.findAncestorStateOfType<EditableTextState>()
      ?.textEditingValue
      .text;
}
