import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../tokens/tokens.dart';
import '../widgets/logo_tile.dart';
import '../widgets/primary_button.dart';
import '../services/vault_service.dart';
import '../services/security_auth_service.dart';
import '../services/auth_sync_service.dart';
import '../services/device_key_store.dart';
import '../services/vault_crypto.dart';

class UnlockScreen extends StatefulWidget {
  final VoidCallback onUnlock;

  const UnlockScreen({super.key, required this.onUnlock});

  @override
  State<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends State<UnlockScreen> with SingleTickerProviderStateMixin {
  final _controller = TextEditingController();
  bool _obscure = true;
  bool _useCode = false;
  bool _busy = false;
  bool _authenticating = false;
  String? _error;
  late AnimationController _shakeController;
  late Animation<double> _shakeAnimation;

  @override
  void initState() {
    super.initState();
    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _shakeAnimation = Tween<double>(begin: 0.0, end: 10.0)
        .chain(CurveTween(curve: Curves.elasticIn))
        .animate(_shakeController);

    // Auto-trigger device fingerprint / pattern / PIN if enabled
    final vault = VaultService();
    _useCode = vault.isWaitingForKey && !vault.waitingHasPassword;
    if (!vault.isWaitingForKey && vault.biometricEnabled && vault.canUseDeviceLock) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _triggerBiometricUnlock());
    }
  }

  Future<void> _triggerBiometricUnlock() async {
    if (_authenticating) return;
    setState(() {
      _authenticating = true;
      _error = null;
    });
    final ok = await SecurityAuthService.authenticateDevice(
      title: 'Unlock NovaVault',
      subtitle: 'Verify with fingerprint, pattern, or PIN',
    );
    if (!mounted) return;
    setState(() => _authenticating = false);
    if (ok) {
      try {
        await VaultService().unlockWithBiometrics();
        widget.onUnlock();
      } on DeviceKeyLost {
        // Android deletes the key when the screen lock is removed.
        _fail(VaultService().hasMasterPassword
            ? 'The screen lock was changed. Use your master password.'
            : 'The screen lock was changed. Use your recovery code.');
      } catch (_) {
        _fail('The device lock did not open the vault. Try again.');
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _shakeController.dispose();
    super.dispose();
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() => _error = message);
    _shakeController.forward(from: 0.0);
  }

  Future<void> _submit() async {
    if (_busy) return;
    final text = _controller.text.trim();
    if (text.isEmpty) {
      return _fail(_useCode ? 'Enter your recovery code' : 'Enter your master password');
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final vault = VaultService();
    var ok = false;
    String? problem;
    try {
      if (vault.isWaitingForKey) {
        await vault.openWaiting(_useCode ? SlotKind.recovery : SlotKind.password, text);
        ok = true;
      } else {
        ok = _useCode ? await vault.unlockWithRecoveryCode(text) : await vault.unlock(text);
      }
    } on CannotOpenVault {
      ok = false;
    } catch (_) {
      problem = 'The vault could not be opened. Nothing was changed.';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      widget.onUnlock();
    } else {
      _fail(problem ??
          (_useCode
              ? 'This recovery code does not fit. Check each group.'
              : 'Incorrect master password. Please try again.'));
    }
  }

  void _switchMethod() => setState(() {
        _useCode = !_useCode;
        _error = null;
        _controller.clear();
      });

  Widget _link(String text, VoidCallback onPressed) => TextButton(
        onPressed: _busy ? null : onPressed,
        child: Text(text, style: GoogleFonts.inter(fontSize: 13, color: NovaTokens.accentBlueDark)),
      );

  @override
  Widget build(BuildContext context) {
    final vault = VaultService();
    final waiting = vault.isWaitingForKey;
    final canUsePassword = waiting ? vault.waitingHasPassword : vault.hasMasterPassword;
    final canUseDevice = !waiting && vault.biometricEnabled && vault.canUseDeviceLock;
    final showField = vault.problem == null && (canUsePassword || _useCode || !canUseDevice);
    final asCode = _useCode || !canUsePassword;
    // Without a password or a fingerprint, the recovery code is the only way.
    _useCode = asCode && showField;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [NovaTokens.darkBgStart, NovaTokens.darkBgMid, NovaTokens.darkBgEnd],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const NovaLogo(isDesktop: true, showWordmark: true),
                  const SizedBox(height: 28),

                  AnimatedBuilder(
                    animation: _shakeAnimation,
                    builder: (context, child) {
                      return Transform.translate(
                        offset: Offset(_shakeAnimation.value * (_shakeController.isAnimating ? 1 : 0), 0),
                        child: child,
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.all(28),
                      decoration: BoxDecoration(
                        color: NovaTokens.darkCard,
                        borderRadius: BorderRadius.circular(NovaTokens.radiusCard),
                        border: Border.all(color: NovaTokens.darkCardBorder, width: 1),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x80000000),
                            blurRadius: 50,
                            offset: Offset(0, 20),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            waiting ? 'Open your synced vault' : 'Unlock your vault',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.inter(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.white),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            vault.problem ??
                                (waiting
                                    ? 'This Google account already has a vault from another device. Enter the '
                                        '${asCode ? 'recovery code' : 'master password'} of that vault. '
                                        'The items on this device will be added to it.'
                                    : !showField
                                        ? 'Verify with your device lock to continue'
                                        : asCode
                                            ? 'Enter the recovery code you wrote down'
                                            : 'Enter your master password to decrypt'),
                            textAlign: TextAlign.center,
                            style: GoogleFonts.inter(fontSize: 13, color: NovaTokens.darkMuted),
                          ),
                          const SizedBox(height: 22),

                          if (showField) ...[
                            // Input
                            TextField(
                              controller: _controller,
                              obscureText: _obscure && !asCode,
                              autofocus: !canUseDevice,
                              style: GoogleFonts.inter(fontSize: 14, color: Colors.white, letterSpacing: _obscure && !asCode ? 2.0 : 0.0),
                              decoration: InputDecoration(
                                hintText: asCode ? 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX' : 'Master password',
                                hintStyle: GoogleFonts.inter(fontSize: 14, color: NovaTokens.darkMuted),
                                filled: true,
                                fillColor: NovaTokens.darkInputBg,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(NovaTokens.radiusInput),
                                  borderSide: BorderSide(color: _error != null ? NovaTokens.dangerRed : NovaTokens.darkInputBorder),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(NovaTokens.radiusInput),
                                  borderSide: BorderSide(color: _error != null ? NovaTokens.dangerRed : NovaTokens.darkInputBorder),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(NovaTokens.radiusInput),
                                  borderSide: BorderSide(color: _error != null ? NovaTokens.dangerRed : NovaTokens.midBlue, width: 1.5),
                                ),
                                suffixIcon: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.content_paste_rounded, color: NovaTokens.accentBlueDark, size: 18),
                                      tooltip: 'Paste from clipboard',
                                      onPressed: () async {
                                        final data = await Clipboard.getData(Clipboard.kTextPlain);
                                        if (data?.text != null && data!.text!.isNotEmpty) {
                                          _controller.text = data.text!;
                                          setState(() => _error = null);
                                        }
                                      },
                                    ),
                                    IconButton(
                                      icon: Icon(_obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined, color: NovaTokens.darkMuted, size: 18),
                                      tooltip: _obscure ? 'Show password' : 'Hide password',
                                      onPressed: () => setState(() => _obscure = !_obscure),
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                ),
                              ),
                              onSubmitted: (_) => _submit(),
                            ),

                            if (_error != null) ...[
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  const Icon(Icons.error_outline_rounded, color: NovaTokens.dangerRed, size: 14),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(_error!, style: GoogleFonts.inter(fontSize: 12, color: NovaTokens.dangerRed)),
                                  ),
                                ],
                              ),
                            ],

                            const SizedBox(height: 18),

                            // Actions
                            Row(
                              children: [
                                Expanded(
                                  child: NovaPrimaryButton(
                                    text: _busy ? 'Opening...' : 'Unlock Vault',
                                    onPressed: _busy ? null : _submit,
                                  ),
                                ),
                                if (canUseDevice) ...[
                                  const SizedBox(width: 10),
                                  Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: const Color(0x1AFFFFFF),
                                      borderRadius: BorderRadius.circular(NovaTokens.radiusButton),
                                      border: Border.all(color: const Color(0x26FFFFFF)),
                                    ),
                                    child: IconButton(
                                      icon: const Icon(Icons.fingerprint_rounded, color: NovaTokens.accentBlueDark, size: 22),
                                      tooltip: 'Unlock with Fingerprint / Device Lock',
                                      onPressed: _triggerBiometricUnlock,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ] else if (vault.problem == null) ...[
                            if (_error != null) ...[
                              Text(_error!,
                                  textAlign: TextAlign.center,
                                  style: GoogleFonts.inter(fontSize: 12, color: NovaTokens.dangerRed)),
                              const SizedBox(height: 12),
                            ],
                            NovaPrimaryButton(
                              text: _authenticating ? 'Verifying...' : 'Unlock with Fingerprint / Device Lock',
                              onPressed: _authenticating ? null : _triggerBiometricUnlock,
                            ),
                          ],
                          if (vault.problem == null) ...[
                            const SizedBox(height: 8),
                            if (waiting || vault.header != null)
                              if (!asCode || !showField)
                                _link('Use recovery code instead', _switchMethod)
                              else if (canUsePassword)
                                _link('Use master password instead', _switchMethod)
                              else if (canUseDevice)
                                _link('Use device lock instead', _switchMethod),
                            if (waiting)
                              _link('Disconnect Google and keep working on this device',
                                  () => AuthSyncService().signOut()),
                          ],
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.shield_outlined, size: 14, color: Color(0x8CFFFFFF)),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Encrypted on this device with AES-256-GCM',
                          style: GoogleFonts.inter(fontSize: 12, color: const Color(0x8CFFFFFF)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
