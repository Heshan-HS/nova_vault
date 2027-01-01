import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:novavault_flutter/main.dart';
import 'package:novavault_flutter/screens/recovery_code_screen.dart';
import 'package:novavault_flutter/screens/settings_screen.dart';
import 'package:novavault_flutter/screens/unlock_screen.dart';
import 'package:novavault_flutter/services/device_key_store.dart';
import 'package:novavault_flutter/services/vault_crypto.dart';
import 'package:novavault_flutter/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Keys implements DeviceKeyStore {
  @override
  Future<String> lock(key, {required bool askUser}) async => String.fromCharCodes(key);
  @override
  Future<Never> unlock(String box, {required bool askUser}) => throw DeviceKeyLost();
}

void main() {
  final vault = VaultService();

  testWidgets(timeout: const Timeout(Duration(seconds: 40)), 'on a PC, Settings shows the new code and the password messages', (t) async {
    passwordCost = (memory: 8192, rounds: 1);
    DeviceKeyStore.instance = _Keys();
    GoogleFonts.config.allowRuntimeFetching = false;
    t.view.physicalSize = const Size(1300, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    await t.runAsync(() async {
      await vault.restart();
      await vault.completeSecuritySetup(
          lockEnabled: false, biometricEnabled: false, masterPassword: null);
      await vault.recoveryCodeSaved();
    });

    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
        await t.pump(const Duration(milliseconds: 300));
        // The fonts come from the internet, which a test does not have.
        for (Object? e = t.takeException(); e != null; e = t.takeException()) {
          if (!'$e'.contains('font') && !'$e'.contains('Multiple exceptions')) throw e;
        }
      }
    }

    Future<void> tap(String text) async {
      final f = find.text(text).last;
      await t.ensureVisible(f);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(f);
      await settle();
    }

    await t.pumpWidget(const NovaVaultApp());
    await settle();

    Future<void> openSettings() async {
      await t.tap(find.byIcon(Icons.settings_outlined).first);
      await settle();
      expect(find.byType(SettingsScreen), findsOneWidget);
    }

    // The password window says what is wrong, and says when it is saved.
    await openSettings();
    await tap('Set Master Password');
    final fields = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    await t.enterText(fields.at(0), 'short');
    await tap('Save password');
    expect(find.textContaining('Too short'), findsOneWidget);
    await t.enterText(fields.at(0), 'correct horse battery');
    await t.enterText(fields.at(1), 'correct horse');
    await tap('Save password');
    expect(find.textContaining('not the same'), findsOneWidget);
    expect(vault.hasMasterPassword, false);
    await t.enterText(fields.at(1), 'correct horse battery');
    await tap('Save password');
    expect(find.text('Master password saved'), findsOneWidget);
    expect(vault.hasMasterPassword, true);
    expect(vault.lockEnabled, true);
    await tap('Close');

    // The new code is on top, not behind Settings.
    await tap('New Recovery Code');
    expect(find.byType(SettingsScreen), findsNothing);
    expect(find.byType(RecoveryCodeScreen), findsOneWidget);
    expect(find.byType(RecoveryCodeScreen).hitTestable(), findsOneWidget);
    await t.runAsync(vault.recoveryCodeSaved);
    await settle();

    // So is the lock.
    await openSettings();
    vault.lock();
    await settle();
    expect(find.byType(SettingsScreen), findsNothing);
    expect(find.byType(UnlockScreen), findsOneWidget);
  });
}
