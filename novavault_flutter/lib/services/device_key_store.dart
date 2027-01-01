import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// Android deleted the key, because the screen lock was removed or reset.
class DeviceKeyLost implements Exception {}

/// Keeps the vault key on this device, locked by the system itself: Android Keystore on a
/// phone, and the Windows account (DPAPI) on a PC.
abstract class DeviceKeyStore {
  static DeviceKeyStore instance =
      Platform.isAndroid ? _AndroidKeys() : (Platform.isWindows ? _WindowsKeys() : _NoKeys());

  /// With [askUser], Android opens it only just after a fingerprint, pattern or PIN.
  Future<String> lock(Uint8List key, {required bool askUser});
  Future<Uint8List> unlock(String box, {required bool askUser});
}

class _AndroidKeys implements DeviceKeyStore {
  static const _channel = MethodChannel('com.novavault.novavault_flutter/keys');

  @override
  Future<String> lock(Uint8List key, {required bool askUser}) async =>
      (await _channel.invokeMethod<String>('lock', {'key': key, 'askUser': askUser}))!;

  @override
  Future<Uint8List> unlock(String box, {required bool askUser}) async {
    try {
      return (await _channel
          .invokeMethod<Uint8List>('unlock', {'box': box, 'askUser': askUser}))!;
    } on PlatformException catch (e) {
      if (e.code == 'KEY_LOST') throw DeviceKeyLost();
      rethrow;
    }
  }
}

final class _Blob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}

typedef _ProtectC = Int32 Function(Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>,
    Pointer<Void>, Uint32, Pointer<_Blob>);
typedef _Protect = int Function(Pointer<_Blob>, Pointer<Void>, Pointer<_Blob>, Pointer<Void>,
    Pointer<Void>, int, Pointer<_Blob>);

class _WindowsKeys implements DeviceKeyStore {
  static final _crypt = DynamicLibrary.open('crypt32.dll');
  static final _protect = _crypt.lookupFunction<_ProtectC, _Protect>('CryptProtectData');
  static final _unprotect = _crypt.lookupFunction<_ProtectC, _Protect>('CryptUnprotectData');
  static final _free = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
          'LocalFree');
  static final _purpose = utf8.encode('NovaVault key 2');
  static const _noWindows = 1;

  Uint8List _run(_Protect call, Uint8List input) => using((arena) {
        Pointer<_Blob> blob(List<int> bytes) {
          final data = arena<Uint8>(bytes.length)..asTypedList(bytes.length).setAll(0, bytes);
          return arena<_Blob>()
            ..ref.size = bytes.length
            ..ref.data = data;
        }

        final from = blob(input), out = arena<_Blob>();
        final ok =
            call(from, nullptr, blob(_purpose), nullptr, nullptr, _noWindows, out);
        from.ref.data.asTypedList(input.length).fillRange(0, input.length, 0);
        if (ok == 0) throw DeviceKeyLost();
        final bytes = Uint8List.fromList(out.ref.data.asTypedList(out.ref.size));
        out.ref.data.asTypedList(out.ref.size).fillRange(0, out.ref.size, 0);
        _free(out.ref.data.cast());
        return bytes;
      });

  @override
  Future<String> lock(Uint8List key, {required bool askUser}) async =>
      base64Encode(_run(_protect, key));

  @override
  Future<Uint8List> unlock(String box, {required bool askUser}) async =>
      _run(_unprotect, base64Decode(box));
}

class _NoKeys implements DeviceKeyStore {
  @override
  Future<String> lock(Uint8List key, {required bool askUser}) => throw DeviceKeyLost();
  @override
  Future<Uint8List> unlock(String box, {required bool askUser}) => throw DeviceKeyLost();
}
