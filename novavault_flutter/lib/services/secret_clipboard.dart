import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// Copies a secret and takes it back after 30 seconds, unless something else was copied since.
abstract class SecretClipboard {
  static const keepFor = Duration(seconds: 30);
  static SecretClipboard instance = Platform.isAndroid
      ? _AndroidClipboard()
      : (Platform.isWindows ? WindowsClipboard() : _PlainClipboard());

  static Future<void> copy(String text) => instance.put(text);

  Future<void> put(String text);

  /// Called when the app closes, because no timer runs after that.
  void clearNow() {}
}

/// Android stops the timers of an app soon after the user leaves it. A system job does not
/// stop, so the native side clears the clipboard.
class _AndroidClipboard extends SecretClipboard {
  static const _channel = MethodChannel('com.novavault.novavault_flutter/clipboard');

  @override
  Future<void> put(String text) => _channel
      .invokeMethod('copy', {'text': text, 'keepForMs': SecretClipboard.keepFor.inMilliseconds});
}

class _PlainClipboard extends SecretClipboard {
  @override
  Future<void> put(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    Timer(SecretClipboard.keepFor, () async {
      final now = await Clipboard.getData(Clipboard.kTextPlain);
      if (now?.text == text) await Clipboard.setData(const ClipboardData(text: ''));
    });
  }
}

/// Also keeps the secret out of the Windows clipboard history (Win + V) and its cloud copy.
class WindowsClipboard extends SecretClipboard {
  static final _user = DynamicLibrary.open('user32.dll');
  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _openClipboard = _user.lookupFunction<Int32 Function(IntPtr), int Function(int)>('OpenClipboard');
  static final _close = _user.lookupFunction<Int32 Function(), int Function()>('CloseClipboard');
  static final _empty = _user.lookupFunction<Int32 Function(), int Function()>('EmptyClipboard');
  static final _set = _user.lookupFunction<IntPtr Function(Uint32, Pointer<Void>), int Function(int, Pointer<Void>)>('SetClipboardData');
  static final _number = _user.lookupFunction<Uint32 Function(), int Function()>('GetClipboardSequenceNumber');
  static final _format = _user.lookupFunction<Uint32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('RegisterClipboardFormatW');
  static final _createWindow = _user.lookupFunction<
      IntPtr Function(Uint32, Pointer<Utf16>, Pointer<Utf16>, Uint32, Int32, Int32, Int32, Int32, IntPtr, IntPtr, IntPtr, Pointer<Void>),
      int Function(int, Pointer<Utf16>, Pointer<Utf16>, int, int, int, int, int, int, int, int, Pointer<Void>)>('CreateWindowExW');
  static final _destroyWindow = _user.lookupFunction<Int32 Function(IntPtr), int Function(int)>('DestroyWindow');
  static final _alloc = _kernel.lookupFunction<Pointer<Void> Function(Uint32, IntPtr), Pointer<Void> Function(int, int)>('GlobalAlloc');
  static final _free = _kernel.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>('GlobalFree');

  static const _unicodeText = 13, _messageOnly = -3;
  static const _keepOut = 'ExcludeClipboardContentFromMonitorProcessing';

  Timer? _timer;
  int? _ours;

  /// Windows gives the clipboard to one program at a time, so a busy one is asked again.
  bool _withClipboard(bool Function() work) => using((arena) {
        final window = _createWindow(0, 'STATIC'.toNativeUtf16(allocator: arena), nullptr, 0, 0, 0,
            0, 0, _messageOnly, 0, 0, nullptr);
        if (window == 0) return false;
        try {
          for (var i = 0; i < 10; i++) {
            if (_openClipboard(window) != 0) {
              try {
                return work();
              } finally {
                _close();
              }
            }
            sleep(const Duration(milliseconds: 10));
          }
          return false;
        } finally {
          _destroyWindow(window);
        }
      });

  bool _give(int format, List<int> units) {
    // Fixed memory, so its handle is also its address. Windows frees it once it has it.
    final data = _alloc(0, (units.length + 1) * 2);
    if (data == nullptr) return false;
    data.cast<Uint16>().asTypedList(units.length + 1)
      ..setAll(0, units)
      ..[units.length] = 0;
    if (_set(format, data) != 0) return true;
    _free(data);
    return false;
  }

  /// False when Windows refused.
  bool write(String text) {
    final done = _withClipboard(() {
      _empty();
      final keepOut = using((a) => _format(_keepOut.toNativeUtf16(allocator: a)));
      return keepOut != 0 && _give(keepOut, const [1]) && _give(_unicodeText, text.codeUnits);
    });
    _ours = done ? _number() : null;
    return done;
  }

  /// Clears only what this app put there. False when the clipboard was busy.
  bool clear() {
    if (_ours == null) return true;
    if (_number() != _ours) {
      _ours = null;
      return true;
    }
    final done = _withClipboard(() => _empty() != 0);
    if (done) _ours = null;
    return done;
  }

  @override
  Future<void> put(String text) async {
    _timer?.cancel();
    if (!write(text)) throw const ClipboardBusy();
    _timer = Timer(SecretClipboard.keepFor, _clearOrRetry);
  }

  void _clearOrRetry() {
    if (!clear()) _timer = Timer(const Duration(seconds: 1), _clearOrRetry);
  }

  @override
  void clearNow() {
    _timer?.cancel();
    clear();
  }
}

/// Another program holds the clipboard, so nothing was copied.
class ClipboardBusy implements Exception {
  const ClipboardBusy();
}
