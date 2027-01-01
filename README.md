<div align="center">
  <img src="novavault_flutter/assets/logo.png" alt="NovaVault Logo" width="96" height="96" />
  <h1>NovaVault</h1>
  <p><strong>Encrypted Cross-Platform Password Manager &amp; 2FA Authenticator</strong></p>
  <p>Built by <a href="https://novagenvpn.com">NovaGenSoftware Solutions</a> · Engineered by Heshan Sathyanga</p>

  <p>
    <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20Android-0A4CE8?style=flat-square" alt="Platforms" />
    <img src="https://img.shields.io/badge/Encryption-AES--256--GCM-10B981?style=flat-square" alt="Encryption" />
    <img src="https://img.shields.io/badge/Architecture-Zero--Knowledge-111827?style=flat-square" alt="Zero-Knowledge" />
    <img src="https://img.shields.io/badge/Framework-Flutter-02569B?style=flat-square" alt="Flutter" />
    <img src="https://img.shields.io/badge/License-MIT-6B7280?style=flat-square" alt="License" />
  </p>
</div>

---

## Overview

**NovaVault** is an enterprise-grade, zero-knowledge password manager and built-in TOTP 2FA authenticator designed for seamless security across **Windows Desktop** and **Android**. Your vault is encrypted locally using **AES-256-GCM** before anything ever touches the cloud, and syncs privately through your own Google Drive `appDataFolder`.

---

## Key Features

- **Encryption on your device (`AES-256-GCM`)**: Since version 1.1.0, every item is encrypted before it is saved or synced. Versions up to 1.0.3 saved readable text; 1.1.0 encrypts that data when it first opens it and replaces the old file on Google Drive.
- **Master Password and Recovery Code**: The vault key is locked with your Master Password (`Argon2id`) and with a 24-character recovery code. Neither is stored, and nobody can reset them.
- **Works without an account**: Items are kept encrypted on the device. Google sign-in is needed only for sync.
- **Private Google Drive AppData Sync**: Multi-account isolated Google OAuth 2.0 sync stored inside your hidden Google Drive `appDataFolder` — only NovaVault can access its encrypted backup file.
- **Built-in 2FA Authenticator (TOTP)**: Live 6-digit rotating codes with countdown rings and one-tap copy, stored alongside your logins.
- **Flexible App Lock & Biometrics**:
  - First-launch security onboarding (`Master Password`, `Device Lock Only`, or `No Lock`).
  - Native Android `BiometricPrompt` & `KeyguardManager` support (Fingerprint, Face, Pattern, PIN).
  - Locks by itself after 5 minutes without use. Choose 1 to 60 minutes, or never, in Settings.
- **Copied secrets are cleared**: What you copy leaves the clipboard after 30 seconds, and stays out of the Windows clipboard history. Android may take a little longer.
- **Vault Health & Security Audit**: Real-time password strength scoring, weak-password detection, and one-tap strong password generator.
- **Native Desktop & Mobile UX**: High-density 3-pane desktop workspace on Windows and responsive touch-first mobile interface on Android.

---

## Download (Ready-to-Install)

Pre-built installers and APKs are published on the [**Releases**](https://github.com/Heshan-HS/nova_vault/releases) page:

| Platform | Package | Direct Download |
| :--- | :--- | :--- |
| **Windows (x64)** | `NovaVault-v1.0.3-Setup.exe` | [Download Windows Installer](https://github.com/Heshan-HS/nova_vault/releases/download/v1.0.3/NovaVault-v1.0.3-Setup.exe) |
| **Android** | `NovaVault-v1.0.3-Android.apk` | [Download Android APK](https://github.com/Heshan-HS/nova_vault/releases/download/v1.0.3/NovaVault-v1.0.3-Android.apk) |

> **Tip:** Both platforms sync automatically with the same Google account — sign in with Google on Windows and Android to keep your vault in sync.

---

## How the Vault Is Locked

1. A random 256-bit vault key encrypts all items with `AES-256-GCM`.
2. The vault key is stored only in locked form: once with a key made from the Master Password (`Argon2id`, 32 MiB, 3 passes), and once with a key made from the recovery code (`HKDF-SHA-256`).
3. Fingerprint and device lock use a key inside the Android Keystore that opens only after the system has checked you. Without an app lock, the vault key is protected by the Android Keystore or by your Windows account.
4. Google Drive gets the same encrypted file. If the file was changed, or cannot be read, the app stops and overwrites nothing.

**Limits:** malware on an unlocked device can read what you can read. Google sign-in tokens are kept in the app's own storage without extra encryption; they give access to the encrypted file only. Text that an older version saved may remain in unused disk space or in old backups, so change important passwords after you update.

---

## Project Structure

```text
├── novavault_flutter/       # Main Flutter application (Windows & Android)
│   ├── lib/
│   │   ├── models/          # VaultItem & data models
│   │   ├── screens/         # Desktop, Mobile, Setup, Unlock, Security & Settings UI
│   │   ├── services/        # VaultService, AuthSyncService, SecurityAuthService
│   │   └── theme/           # Light & Dark design tokens
│   ├── android/             # Native Kotlin MainActivity (OAuth deep-link + BiometricPrompt)
│   ├── windows/             # Windows runner & app icon resources
│   └── installer/           # Inno Setup script (novavault.iss)
├── novavault-web/           # Web companion UI (React + TypeScript + Vite)
└── LICENSE
```

---

## Build From Source

### Prerequisites
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (3.x+)
- Visual Studio with **Desktop development with C++** (for Windows builds)
- Android SDK / JDK 17 (for Android APK builds)
- [Inno Setup 6](https://jrsoftware.org/isinfo.php) (optional, for building the Windows `.exe` installer)

### 1. Clone & Fetch Dependencies
```bash
git clone https://github.com/Heshan-HS/nova_vault.git
cd nova_vault/novavault_flutter
flutter pub get
```

### 2. Configure Google OAuth (Optional for Cloud Sync)
Pass your Google OAuth Desktop Client Secret at build time using `--dart-define`:
```bash
flutter run -d windows --dart-define=GOOGLE_CLIENT_SECRET=your_client_secret
```

### 3. Build Release Binaries
**Windows:**
```bash
flutter build windows --release
```
**Android APK:**
```bash
flutter build apk --release
```

---

## About & Contact

Developed by **NovaGenSoftware Solutions** — **Heshan Sathyanga**.

- Website: [novagenvpn.com](https://novagenvpn.com)
- Email: [novagensoftware@gmail.com](mailto:novagensoftware@gmail.com)
- License: [MIT](LICENSE)
