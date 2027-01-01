@TestOn('windows')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novavault_flutter/services/secret_clipboard.dart';

final _user = DynamicLibrary.open('user32.dll');

/// Gives this process an empty desktop with a clipboard of its own, so the test never touches
/// what the developer has copied.
void _ownClipboard() {
  final station = _user.lookupFunction<IntPtr Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>),
      int Function(Pointer<Utf16>, int, int, Pointer<Void>)>('CreateWindowStationW')(nullptr, 0, 0x10000000, nullptr);
  expect(station, isNot(0));
  expect(_user.lookupFunction<Int32 Function(IntPtr), int Function(int)>('SetProcessWindowStation')(station), isNot(0));
  final desktop = using((a) => _user.lookupFunction<
      IntPtr Function(Pointer<Utf16>, Pointer<Void>, Pointer<Void>, Uint32, Uint32, Pointer<Void>),
      int Function(Pointer<Utf16>, Pointer<Void>, Pointer<Void>, int, int, Pointer<Void>)>('CreateDesktopW')(
      'test'.toNativeUtf16(allocator: a), nullptr, nullptr, 0, 0x10000000, nullptr));
  expect(desktop, isNot(0));
  expect(_user.lookupFunction<Int32 Function(IntPtr), int Function(int)>('SetThreadDesktop')(desktop), isNot(0));
}

String? _read() {
  final open = _user.lookupFunction<Int32 Function(IntPtr), int Function(int)>('OpenClipboard');
  final get = _user.lookupFunction<Pointer<Utf16> Function(Uint32), Pointer<Utf16> Function(int)>('GetClipboardData');
  final close = _user.lookupFunction<Int32 Function(), int Function()>('CloseClipboard');
  expect(open(0), isNot(0));
  final p = get(13), text = p == nullptr ? null : p.toDartString();
  close();
  return text;
}

bool _keptOut() => using((a) {
      final format = _user.lookupFunction<Uint32 Function(Pointer<Utf16>), int Function(Pointer<Utf16>)>('RegisterClipboardFormatW')(
          'ExcludeClipboardContentFromMonitorProcessing'.toNativeUtf16(allocator: a));
      return _user.lookupFunction<Int32 Function(Uint32), int Function(int)>('IsClipboardFormatAvailable')(format) != 0;
    });

void main() {
  test('a secret is taken back, and a later copy is left alone', () {
    _ownClipboard();
    final app = WindowsClipboard(), other = WindowsClipboard();
    expect(app.write('රහස් Kite#72 🔑'), true);
    expect(_read(), 'රහස් Kite#72 🔑');
    expect(_keptOut(), true);
    expect(app.clear(), true);
    expect(_read(), isNull);

    expect(app.write('secret'), true);
    expect(other.write('something else'), true);
    expect(app.clear(), true);
    expect(_read(), 'something else');
  });
}
