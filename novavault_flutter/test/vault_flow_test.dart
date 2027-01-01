import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novavault_flutter/models/vault_item.dart';
import 'package:novavault_flutter/services/auth_sync_service.dart';
import 'package:novavault_flutter/services/device_key_store.dart';
import 'package:novavault_flutter/services/security_auth_service.dart';
import 'package:novavault_flutter/services/vault_crypto.dart';
import 'package:novavault_flutter/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stands in for the Keystore.
class FakeKeys implements DeviceKeyStore {
  final saved = <String, Uint8List>{};
  bool lost = false;
  bool refuse = false;
  @override
  Future<String> lock(Uint8List key, {required bool askUser}) async {
    if (refuse) throw PlatformException(code: 'KEY_ERROR');
    final name = 'box${saved.length}-$askUser';
    saved[name] = Uint8List.fromList(key);
    return name;
  }

  @override
  Future<Uint8List> unlock(String box, {required bool askUser}) async {
    if (lost || !box.endsWith('$askUser')) throw DeviceKeyLost();
    return Uint8List.fromList(saved[box]!);
  }
}

/// Stands in for Google Drive, old versions included.
class FakeDrive {
  List<String>? versions;
  int status = 200;
  bool refuseDelete = false;
  final sent = <String>[];
  Future<void> Function()? duringUpload;

  Future<({int statusCode, String body})> call(
      String url, String method, Map<String, String> headers, String? body) async {
    ({int statusCode, String body}) ok(Object? o) => (statusCode: 200, body: jsonEncode(o));
    if (status != 200) return (statusCode: status, body: '');
    final v = versions;
    if (url.contains('uploadType=')) {
      sent.add(body!);
      final wait = duringUpload;
      duringUpload = null;
      await wait?.call();
      if (method == 'POST') {
        versions = [body.split('\r\n\r\n')[2].split('\r\n--')[0]];
      } else {
        v!.add(body);
      }
      return ok({'id': 'f1'});
    }
    if (method == 'DELETE') {
      if (refuseDelete) return (statusCode: 403, body: '');
      v![int.parse(url.split('/').last)] = '';
      return (statusCode: 204, body: '');
    }
    if (url.contains('/revisions')) {
      return ok({
        'revisions': [
          for (var i = 0; i < v!.length; i++)
            if (v[i].isNotEmpty) {'id': '$i', 'modifiedTime': '2027-01-01T00:00:${10 + i}Z'}
        ]
      });
    }
    if (url.contains('alt=media')) {
      return v == null ? (statusCode: 404, body: '') : (statusCode: 200, body: v.last);
    }
    return ok({
      'files': [
        if (v != null) {'id': 'f1'}
      ]
    });
  }
}

const secret = 'S3cret-Passw0rd!';
const master = 'correct horse battery';
VaultItem item(String id, [String password = secret]) =>
    VaultItem.fromJson({'id': id, 'name': 'Name $id', 'password': password, 'username': 'u'});
String plain(List<String> ids) => jsonEncode([for (final i in ids) item(i).toJson()]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final vault = VaultService();
  final sync = AuthSyncService();
  late FakeKeys keys;
  late FakeDrive drive;
  late bool phone;

  setUpAll(() => passwordCost = (memory: 8192, rounds: 1));

  Future<SharedPreferences> start(Map<String, Object> saved) async {
    SharedPreferences.setMockInitialValues(saved);
    await vault.restart();
    await sync.init();
    return SharedPreferences.getInstance();
  }

  const account = {
    'nv_is_logged_in': true,
    'nv_user_email': 'sample@example.com',
    'nv_access_token': 'token',
  };

  setUp(() {
    keys = FakeKeys();
    DeviceKeyStore.instance = keys;
    SecurityAuthService.isPhone = true;
    drive = FakeDrive();
    sync.httpForTests = drive.call;
    phone = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('com.novavault.novavault_flutter/oauth'), (c) async => phone);
  });

  Future<void> settle() => sync.syncWithGoogleDrive();
  List<String> ids() => vault.items.map((i) => i.id).toList()..sort();
  void nothingReadable(SharedPreferences p) {
    for (final k in p.getKeys()) {
      expect('${p.get(k)}', isNot(contains(secret)), reason: k);
      expect('${p.get(k)}', isNot(contains(master)), reason: k);
    }
  }

  Future<void> setup({String? password = master, bool lock = true, bool bio = false}) async {
    await vault.completeSecuritySetup(
        lockEnabled: lock, biometricEnabled: bio, masterPassword: password);
    await vault.recoveryCodeSaved();
  }

  test('a new user without Google keeps the items, encrypted, after a restart', () async {
    final p = await start({});
    expect(vault.securitySetupDone, false);
    await setup();
    await vault.setAllItems([item('a')]);
    nothingReadable(p);
    vault.lock();
    expect(vault.isLocked, true);
    expect(vault.items, isEmpty);
    await vault.restart();
    expect(vault.isLocked, true);
    expect(await vault.unlock('wrong password!'), false);
    expect(vault.items, isEmpty);
    expect(await vault.unlock(master), true);
    expect(vault.items.single.password, secret);
  });

  test('old data moves, and its plain text is gone', () async {
    final p = await start({
      ...account,
      'nv_security_setup_done': true,
      'nv_master_password': master,
      'nv_has_master_password': true,
      'nv_vault_items_sample@example.com': plain(['a', 'b']),
      'nv_vault_items_other@example.com': plain(['x']),
      'nv_cloud_sync_cache': plain(['a']),
    });
    expect(vault.isLocked, true);
    expect(await vault.unlock('wrong password!'), false);
    expect(p.getString('nv_master_password'), master);
    expect(await vault.unlock(master), true);
    expect(ids(), ['a', 'b']);
    expect(vault.recoveryCodeToShow, isNotNull);
    nothingReadable(p);
    await settle();
    await vault.loadForUser('other@example.com');
    expect(ids(), ['x']);
  });

  test('an item that the old app saved twice comes over once', () async {
    await start({
      ...account,
      'nv_security_setup_done': true,
      'nv_master_password': master,
      'nv_vault_items': jsonEncode([item('a', 'older').toJson(), item('c').toJson()]),
      'nv_vault_items_sample@example.com': plain(['a', 'b']),
    });
    expect(await vault.unlock(master), true);
    expect(ids(), ['a', 'b', 'c']);
    expect(vault.items.firstWhere((i) => i.id == 'a').password, secret);
  });

  test('a short old password must be replaced first, and nothing is lost', () async {
    final p = await start({
      'nv_security_setup_done': true,
      'nv_master_password': '1234',
      'nv_vault_items': plain(['a']),
    });
    expect(await vault.unlock('1234'), true);
    expect(vault.isLocked, true);
    expect(vault.securitySetupDone, false);
    await setup();
    expect(ids(), ['a']);
    nothingReadable(p);
  });

  test('a fingerprint user keeps the password too', () async {
    await start({
      'nv_security_setup_done': true,
      'nv_master_password': master,
      'nv_biometric_enabled': true,
      'nv_vault_items': plain(['a']),
    });
    await vault.unlockWithBiometrics();
    expect(ids(), ['a']);
    vault.lock();
    await vault.unlockWithBiometrics();
    expect(ids(), ['a']);
    vault.lock();
    expect(await vault.unlock(master), true);
  });

  test('a move that was cut short starts again', () async {
    final p = await start({
      'nv_security_setup_done': true,
      'nv_master_password': master,
      'nv_vault_items': plain(['a']),
      'nv_move_done': false,
      'nv_vault2_local': '{"half',
    });
    expect(await vault.unlock(master), true);
    expect(ids(), ['a']);
    nothingReadable(p);
  });

  test('plain text left after the move is taken in and removed', () async {
    final p = await start({});
    await setup();
    await vault.setAllItems([item('a')]);
    await p.setString('nv_vault_items', plain(['a', 'late']));
    await vault.restart();
    expect(await vault.unlock(master), true);
    expect(ids(), ['a', 'late']);
    nothingReadable(p);
  });

  test('when the Keystore refuses, old data stays complete', () async {
    final p = await start({
      'nv_security_setup_done': true,
      'nv_biometric_enabled': true,
      'nv_vault_items': plain(['a']),
    });
    keys.refuse = true;
    await expectLater(vault.unlockWithBiometrics(), throwsA(anything));
    expect(vault.isLocked, true);
    expect(p.getString('nv_vault_items'), plain(['a']));
    keys.refuse = false;
    await vault.unlockWithBiometrics();
    expect(ids(), ['a']);
  });

  test('device lock only: a lost key needs the recovery code', () async {
    await start({});
    await vault.completeSecuritySetup(
        lockEnabled: true, biometricEnabled: true, masterPassword: null);
    final code = vault.recoveryCodeToShow!;
    await vault.recoveryCodeSaved();
    await vault.setAllItems([item('a')]);
    await vault.restart();
    keys.lost = true;
    await expectLater(vault.unlockWithBiometrics(), throwsA(isA<DeviceKeyLost>()));
    expect(await vault.unlockWithRecoveryCode(RecoveryCode.create()), false);
    expect(await vault.unlockWithRecoveryCode(code), true);
    expect(ids(), ['a']);
  });

  test('no lock: opens by itself, and the code is shown until it is saved', () async {
    await start({});
    await vault.completeSecuritySetup(
        lockEnabled: false, biometricEnabled: false, masterPassword: null);
    final first = vault.recoveryCodeToShow!;
    await vault.restart();
    expect(vault.isLocked, false);
    final second = vault.recoveryCodeToShow!;
    expect(second, isNot(first));
    await vault.recoveryCodeSaved();
    await vault.restart();
    expect(vault.recoveryCodeToShow, isNull);
    expect(await vault.setLockEnabled(true), false);
    keys.lost = true;
    await vault.restart();
    expect(vault.isLocked, true);
    expect(await vault.unlockWithRecoveryCode(first), false);
    expect(await vault.unlockWithRecoveryCode(second), true);
  });

  test('a forgotten password is replaced with the code', () async {
    await start({});
    await vault.completeSecuritySetup(
        lockEnabled: true, biometricEnabled: false, masterPassword: master);
    final code = vault.recoveryCodeToShow!;
    await vault.recoveryCodeSaved();
    expect(await vault.changeMasterPassword('wrong password!', 'another long one'), false);
    await vault.restart();
    expect(await vault.unlockWithRecoveryCode(code), true);
    expect(await vault.changeMasterPassword('', 'short'), false);
    expect(await vault.changeMasterPassword('', 'another long one'), true);
    await vault.restart();
    expect(await vault.unlock(master), false);
    expect(await vault.unlock('another long one'), true);
  });

  test('a damaged vault is left alone', () async {
    final p = await start({'nv_security_setup_done': true, 'nv_vault2_local': '{"half'});
    expect(vault.problem, isNotNull);
    expect(vault.securitySetupDone, true);
    expect(p.getString('nv_vault2_local'), '{"half');
  });

  group('Google Drive', () {
    test('gets only the encrypted vault', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('a')]);
      await settle();
      expect(sync.syncStatus, startsWith('Synced'));
      expect(drive.sent, isNotEmpty);
      expect(drive.sent.join(), isNot(contains(secret)));
      expect(drive.sent.join(), isNot(contains('Name a')));
    });

    test('old readable versions are replaced and deleted', () async {
      drive.versions = [plain(['old']), plain(['old', 'cloud'])];
      final p = await start(account);
      drive.refuseDelete = true;
      await setup();
      await settle();
      expect(ids(), ['cloud', 'old']);
      expect(drive.versions!.last, isNot(contains(secret)));
      expect(sync.syncStatus, contains('still to be removed'));
      drive.refuseDelete = false;
      await settle();
      expect(drive.versions!.join(), isNot(contains(secret)));
      nothingReadable(p);
    });

    test('a readable file put there later is not trusted', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('a')]);
      await settle();
      drive.versions!.add(plain(['planted']));
      await settle();
      expect(ids(), ['a']);
      expect(drive.versions!.join(), isNot(contains('planted')));
    });

    test('nothing is uploaded when the file cannot be read', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('a')]);
      await settle();
      final before = drive.sent.length;
      final j = jsonDecode(drive.versions!.last) as Map<String, dynamic>;
      for (final bad in [
        jsonEncode({...j, 'revision': 50}),
        jsonEncode({...j, 'version': 3}),
        '{"half',
      ]) {
        drive.versions!.add(bad);
        await settle();
        expect(ids(), ['a']);
        expect(drive.versions!.last, bad);
      }
      drive.status = 500;
      await vault.setAllItems([item('a'), item('b')]);
      await settle();
      expect(drive.sent.length, before);
      expect(vault.hasPendingSync, true);
    });

    test('a second device opens it with the password, and both sets stay', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('pc')]);
      await settle();

      await start({});
      await setup(password: 'phone password here');
      await vault.setAllItems([item('phone')]);
      SharedPreferences.getInstance().then((p) {
        account.forEach((k, v) => v is bool ? p.setBool(k, v) : p.setString(k, v as String));
      });
      await sync.init();
      await vault.loadForUser('sample@example.com');
      final before = drive.sent.length;
      await settle();
      expect(vault.isWaitingForKey, true);
      expect(drive.sent.length, before);
      await expectLater(vault.openWaiting(SlotKind.password, 'phone password here'),
          throwsA(isA<CannotOpenVault>()));
      expect(vault.isWaitingForKey, true);
      await vault.openWaiting(SlotKind.password, master);
      await settle();
      expect(ids(), ['pc', 'phone']);
      await vault.restart();
      expect(await vault.unlock('phone password here'), false);
      expect(await vault.unlock(master), true);
      expect(ids(), ['pc', 'phone']);
    });

    test('joining a vault without a password keeps a lock on the phone', () async {
      await start(account);
      await vault.completeSecuritySetup(
          lockEnabled: false, biometricEnabled: false, masterPassword: null);
      final code = vault.recoveryCodeToShow!;
      await vault.recoveryCodeSaved();
      await vault.setAllItems([item('pc')]);
      await settle();
      await start(account);
      await setup(password: 'phone password here');
      await settle();
      expect(vault.waitingHasPassword, false);
      await vault.openWaiting(SlotKind.recovery, code);
      expect(vault.lockEnabled, true);
      await vault.restart();
      expect(vault.isLocked, true);
      await vault.unlockWithBiometrics();
      expect(ids(), ['pc']);
    });

    test('sign-in cancelled at the password gives the items back', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('pc')]);
      await settle();
      await start({});
      await setup(password: 'phone password here');
      await vault.setAllItems([item('phone')]);
      final p = await SharedPreferences.getInstance();
      account.forEach((k, v) => v is bool ? p.setBool(k, v) : p.setString(k, v as String));
      await sync.init();
      await vault.loadForUser('sample@example.com');
      await settle();
      expect(vault.isWaitingForKey, true);
      await sync.signOut();
      expect(vault.isWaitingForKey, false);
      expect(ids(), ['phone']);
      await vault.restart();
      expect(await vault.unlock('phone password here'), true);
      expect(ids(), ['phone']);
    });

    test('a new password reaches the other device', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('a')]);
      await settle();
      final p = await SharedPreferences.getInstance();
      final other = {for (final k in p.getKeys()) k: p.get(k)!};
      expect(await vault.changeMasterPassword(master, 'another long one'), true);
      await settle();
      await start(other);
      expect(await vault.unlock(master), true);
      await settle();
      await vault.restart();
      expect(await vault.unlock(master), false);
      expect(await vault.unlock('another long one'), true);
      expect(ids(), ['a']);
    });

    test('an old password or code opens no copy that is left', () async {
      await start({
        ...account,
        'nv_security_setup_done': true,
        'nv_master_password': master,
        'nv_vault_items_sample@example.com': plain(['a']),
        'nv_vault_items_other@example.com': plain(['x']),
      });
      await vault.unlock(master);
      final oldCode = vault.recoveryCodeToShow!;
      await vault.recoveryCodeSaved();
      await settle();
      await vault.newRecoveryCode();
      final newCode = vault.recoveryCodeToShow!;
      await vault.recoveryCodeSaved();
      await vault.changeMasterPassword(master, 'another long one');
      await settle();
      final p = await SharedPreferences.getInstance();
      final copies = [
        for (final k in p.getKeys())
          if (k.startsWith('nv_vault2_')) p.getString(k)!,
        ...drive.versions!.where((v) => v.isNotEmpty),
      ];
      expect(copies.length, 3);
      for (final c in copies) {
        final h = SealedVault.decode(c).header;
        await expectLater(
            h.unlock(SlotKind.recovery, oldCode), throwsA(isA<CannotOpenVault>()));
        await expectLater(h.unlock(SlotKind.password, master), throwsA(isA<CannotOpenVault>()));
        await h.unlock(SlotKind.recovery, newCode);
      }
      await vault.loadForUser('other@example.com');
      expect(ids(), ['x']);
    });

    test('a change made during an upload is sent too', () async {
      await start(account);
      await setup();
      drive.duringUpload = () => vault.setAllItems([item('a'), item('b')]);
      await vault.setAllItems([item('a')]);
      await settle();
      await settle();
      expect(ids(), ['a', 'b']);
      expect(vault.hasPendingSync, false);
      await start(account);
      // Nothing local: another vault, so it asks instead of writing over.
      await setup(password: 'phone password here');
      await settle();
      await vault.openWaiting(SlotKind.password, master);
      expect(ids(), ['a', 'b']);
    });

    test('deleted and cleared items do not come back', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('a'), item('b')]);
      await settle();
      await vault.clearAllItems();
      await settle();
      expect(ids(), isEmpty);
      expect(vault.hasPendingSync, false);
    });

    test('a locked vault does not sync', () async {
      await start(account);
      await setup();
      await vault.setAllItems([item('a')]);
      await settle();
      final before = drive.sent.length;
      vault.lock();
      await settle();
      expect(drive.sent.length, before);
      expect(sync.syncStatus, contains('Unlock'));
    });
  });
}
