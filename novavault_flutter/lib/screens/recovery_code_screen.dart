import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../services/vault_service.dart';
import '../tokens/tokens.dart';
import '../widgets/logo_tile.dart';
import '../widgets/primary_button.dart';

/// Shows the recovery code once, and waits until the user has written it down.
class RecoveryCodeScreen extends StatefulWidget {
  const RecoveryCodeScreen({super.key});

  @override
  State<RecoveryCodeScreen> createState() => _RecoveryCodeScreenState();
}

class _RecoveryCodeScreenState extends State<RecoveryCodeScreen> {
  bool _saved = false;

  @override
  Widget build(BuildContext context) {
    final vault = VaultService();
    final code = vault.recoveryCodeToShow ?? '';
    final groups = code.split('-');
    TextStyle style(double size, Color color, [FontWeight weight = FontWeight.w400]) =>
        GoogleFonts.inter(fontSize: size, color: color, fontWeight: weight, height: 1.45);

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
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const NovaLogo(isDesktop: true, showWordmark: true),
                    const SizedBox(height: 24),
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: NovaTokens.darkCard,
                        borderRadius: BorderRadius.circular(NovaTokens.radiusCard),
                        border: Border.all(color: NovaTokens.darkCardBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text('Write down your recovery code',
                              textAlign: TextAlign.center,
                              style: style(19, Colors.white, FontWeight.w700)),
                          const SizedBox(height: 8),
                          Text(
                            vault.hasMasterPassword
                                ? 'It opens your vault if you forget the master password. Without the password '
                                    'and this code, nobody can open the vault, and we cannot reset it.'
                                : 'You need it to open your vault on a new device, or if the screen lock is '
                                    'removed. We have no copy and cannot make another one for you.',
                            textAlign: TextAlign.center,
                            style: style(13, NovaTokens.darkMuted),
                          ),
                          const SizedBox(height: 18),
                          Container(
                            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
                            decoration: BoxDecoration(
                              color: NovaTokens.darkInputBg,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: NovaTokens.darkInputBorder),
                            ),
                            child: Semantics(
                              label: code,
                              excludeSemantics: true,
                              child: Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 18,
                                runSpacing: 8,
                                children: [
                                  for (final g in groups)
                                    Text(g,
                                        style: GoogleFonts.jetBrainsMono(
                                            fontSize: 19,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 2,
                                            color: Colors.white)),
                                ],
                              ),
                            ),
                          ),
                          Align(
                            child: TextButton.icon(
                              onPressed: () {
                                Clipboard.setData(ClipboardData(text: code));
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                                    content: Text('Copied. Keep it somewhere other than this vault')));
                              },
                              icon: const Icon(Icons.copy_rounded, size: 16, color: NovaTokens.accentBlueDark),
                              label: Text('Copy code', style: style(13, NovaTokens.accentBlueDark)),
                            ),
                          ),
                          CheckboxListTile(
                            value: _saved,
                            onChanged: (v) => setState(() => _saved = v ?? false),
                            controlAffinity: ListTileControlAffinity.leading,
                            contentPadding: EdgeInsets.zero,
                            activeColor: NovaTokens.midBlue,
                            title: Text('I saved the code outside this device', style: style(13, Colors.white)),
                          ),
                          const SizedBox(height: 10),
                          Opacity(
                            opacity: _saved ? 1 : 0.45,
                            child: NovaPrimaryButton(
                              text: 'Open my vault',
                              height: 46,
                              onPressed: _saved ? vault.recoveryCodeSaved : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
