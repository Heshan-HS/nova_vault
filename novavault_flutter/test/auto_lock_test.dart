import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:novavault_flutter/main.dart';
import 'package:novavault_flutter/screens/unlock_screen.dart';
import 'package:novavault_flutter/services/auto_lock.dart';
import 'package:novavault_flutter/services/vault_crypto.dart';
import 'package:novavault_flutter/services/vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _master = 'correct horse battery';

void main() {
  final vault = VaultService();
  var now = DateTime(2027);

  /// An open vault with a master password.
  Future<void> openVault(WidgetTester t) => t.runAsync(() async {
        passwordCost = (memory: 8192, rounds: 1);
        GoogleFonts.config.allowRuntimeFetching = false;
        SharedPreferences.setMockInitialValues({});
        await vault.restart();
        await vault.completeSecuritySetup(
            lockEnabled: true, biometricEnabled: false, masterPassword: _master);
      });

  group('the clock', () {
    late AutoLock auto;
    Future<void> begin(WidgetTester t) async {
      await openVault(t);
      auto = AutoLock(vault: vault, now: () => now);
      addTearDown(auto.stop);
      await auto.start();
    }

    /// Real work, such as the encryption. Its timers run in real time, so `check` starts the
    /// rest of the wait again in the time of the test. It does not count as use.
    Future<void> real(WidgetTester t, Future<void> Function() work) async {
      await t.runAsync(work);
      auto.check();
    }

    Future<void> wait(WidgetTester t, Duration d) async {
      now = now.add(d);
      await t.pump(d);
    }

    testWidgets('waits for the recovery code, then locks after five quiet minutes', (t) async {
      await begin(t);
      await wait(t, const Duration(minutes: 20));
      expect(vault.isLocked, false);
      await real(t, vault.recoveryCodeSaved);
      await wait(t, const Duration(minutes: 4, seconds: 59));
      auto.used();
      await wait(t, const Duration(minutes: 4, seconds: 59));
      expect(vault.isLocked, false);
      await wait(t, const Duration(seconds: 1));
      expect(vault.isLocked, true);

      // Opening it again starts a new wait.
      await real(t, () => vault.unlock(_master));
      await wait(t, const Duration(minutes: 4));
      expect(vault.isLocked, false);
      await wait(t, const Duration(minutes: 1));
      expect(vault.isLocked, true);
    });

    testWidgets('a touch after a long sleep does not keep it open', (t) async {
      await begin(t);
      await real(t, vault.recoveryCodeSaved);
      now = now.add(const Duration(hours: 8)); // The timer slept too.
      auto.used();
      expect(vault.isLocked, true);
    });

    testWidgets('the chosen time is kept, and never means never', (t) async {
      await begin(t);
      await real(t, vault.recoveryCodeSaved);
      await auto.setMinutes(0);
      await wait(t, const Duration(days: 1));
      expect(vault.isLocked, false);
      await auto.setMinutes(1);
      final next = AutoLock(vault: vault, now: () => now);
      addTearDown(next.stop);
      await next.start();
      expect(next.minutes, 1);
      await wait(t, const Duration(minutes: 1));
      expect(vault.isLocked, true);
    });

    testWidgets('a vault without a lock stays open', (t) async {
      await begin(t);
      await real(t, vault.recoveryCodeSaved);
      await real(t, () => vault.setLockEnabled(false));
      await wait(t, const Duration(hours: 1));
      expect(vault.isLocked, false);
    });

    testWidgets('typing on a phone keyboard counts as use', (t) async {
      await begin(t);
      await real(t, vault.recoveryCodeSaved);
      await t.pumpWidget(const MaterialApp(home: Material(child: TextField(autofocus: true))));
      await t.pump();
      await wait(t, const Duration(minutes: 3));
      await t.enterText(find.byType(TextField), 'a long note');
      await wait(t, const Duration(minutes: 2));
      expect(vault.isLocked, false);
      await wait(t, const Duration(minutes: 5));
      expect(vault.isLocked, true);
    });
  });

  testWidgets('the app counts touches, keys and the mouse, and shows the lock', (t) async {
    await openVault(t);
    await t.runAsync(vault.recoveryCodeSaved);
    t.view.physicalSize = const Size(1300, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final auto = AutoLock.instance;
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 200));
        for (Object? e = t.takeException(); e != null; e = t.takeException()) {
          if (!'$e'.contains('font') && !'$e'.contains('Multiple exceptions')) throw e;
        }
      }
    }

    var uses = 0;
    await t.pumpWidget(const NovaVaultApp());
    await settle();
    expect(find.byType(UnlockScreen), findsNothing);
    AutoLock.onUse = () => uses++;
    addTearDown(() => AutoLock.onUse = null);
    await t.tapAt(const Offset(650, 20));
    expect(uses, greaterThan(0));
    uses = 0;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(uses, greaterThan(0));
    uses = 0;
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 10));
    await mouse.moveTo(const Offset(400, 400));
    expect(uses, greaterThan(0));
    await mouse.removePointer();

    vault.lock();
    await settle();
    expect(find.byType(UnlockScreen), findsOneWidget);
    expect(auto.check(), false);
    await t.pumpWidget(const SizedBox());
  });
}
