import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

/// How a vault is locked.
///
/// One random 256-bit vault key encrypts every item with AES-256-GCM. The vault key itself
/// is stored only in "slots": one is locked with the master password (Argon2id), one with
/// the recovery code (HKDF). The same text goes to the disk and to Google Drive, and neither
/// place ever gets the vault key, the password or the code.

/// The password or the code does not fit, or someone changed the vault.
class CannotOpenVault implements Exception {
  const CannotOpenVault();
  @override
  String toString() => 'This password or code does not open the vault.';
}

/// The text is not a vault this version can read.
class NotAVault implements Exception {
  const NotAVault(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

const _format = 'novavault';
const _version = 2;
final _random = Random.secure();
final _aes = AesGcm.with256bits();

Uint8List randomBytes(int n) =>
    Uint8List.fromList(List<int>.generate(n, (_) => _random.nextInt(256)));

Future<Uint8List> _seal(List<int> key, List<int> clear, String context) async {
  final box = await _aes.encrypt(clear,
      secretKey: SecretKey(key), nonce: randomBytes(12), aad: utf8.encode(context));
  return Uint8List.fromList(box.concatenation());
}

Future<Uint8List> _open(List<int> key, List<int> sealed, String context) async {
  if (sealed.length < 28) throw const CannotOpenVault();
  try {
    return Uint8List.fromList(await _aes.decrypt(
      SecretBox.fromConcatenation(sealed, nonceLength: 12, macLength: 16),
      secretKey: SecretKey(key),
      aad: utf8.encode(context),
    ));
  } on SecretBoxAuthenticationError {
    throw const CannotOpenVault();
  }
}

/// Work needed for each guess of the password. Saved with the slot, so it can grow later.
@visibleForTesting
({int memory, int rounds}) passwordCost = (memory: 32768, rounds: 3);

typedef _Guess = ({String secret, Uint8List salt, int memory, int rounds});

Future<Uint8List> _argon(_Guess g) async {
  final key = await Argon2id(
          parallelism: 1, memory: g.memory, iterations: g.rounds, hashLength: 32)
      .deriveKey(secretKey: SecretKey(utf8.encode(g.secret)), nonce: g.salt);
  return Uint8List.fromList(await key.extractBytes());
}

/// Spaces at the ends come from pasting, so they never count.
String cleanPassword(String password) => password.trim();

enum SlotKind { password, recovery }

class VaultSlot {
  const VaultSlot(this.kind, this.salt, this.box, this.memory, this.rounds);
  final SlotKind kind;
  final Uint8List salt;
  final Uint8List box;
  final int memory;
  final int rounds;

  static Future<VaultSlot> make(
      SlotKind kind, String secret, Uint8List vaultKey, String vaultId) async {
    final cost = kind == SlotKind.password ? passwordCost : (memory: 0, rounds: 0);
    final salt = randomBytes(16);
    final key = await _slotKey(kind, secret, salt, cost.memory, cost.rounds);
    return VaultSlot(kind, salt, await _seal(key, vaultKey, _slotContext(kind, vaultId)),
        cost.memory, cost.rounds);
  }

  Future<Uint8List> open(String secret, String vaultId) async =>
      _open(await _slotKey(kind, secret, salt, memory, rounds), box, _slotContext(kind, vaultId));

  static String _slotContext(SlotKind kind, String id) => '$_format|$_version|${kind.name}|$id';

  static Future<Uint8List> _slotKey(
      SlotKind kind, String secret, Uint8List salt, int memory, int rounds) async {
    if (kind == SlotKind.password) {
      // On another thread, because it is meant to be slow.
      return compute(_argon,
          (secret: cleanPassword(secret), salt: salt, memory: memory, rounds: rounds));
    }
    final code = RecoveryCode.read(secret);
    if (code == null) throw const CannotOpenVault();
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
        secretKey: SecretKey(code), nonce: salt, info: utf8.encode('$_format recovery'));
    return Uint8List.fromList(await key.extractBytes());
  }

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'salt': base64Encode(salt),
        'memory': memory,
        'rounds': rounds,
        'box': base64Encode(box),
      };

  factory VaultSlot.fromJson(Map<String, dynamic> j) {
    final kind = SlotKind.values.byName(j['kind'] as String);
    final memory = j['memory'] as int, rounds = j['rounds'] as int;
    // A changed file must not be able to freeze the phone.
    if (kind == SlotKind.password &&
        (memory < 8192 || memory > 262144 || rounds < 1 || rounds > 10)) {
      throw const FormatException('cost');
    }
    return VaultSlot(
        kind, base64Decode(j['salt'] as String), base64Decode(j['box'] as String), memory, rounds);
  }
}

/// The locks of a vault. [revision] grows when a lock changes, so the newest one wins.
class VaultHeader {
  const VaultHeader(this.id, this.revision, this.slots);
  final String id;
  final int revision;
  final List<VaultSlot> slots;

  bool get hasPassword => slots.any((s) => s.kind == SlotKind.password);

  VaultHeader withSlot(VaultSlot slot) => VaultHeader(
      id, revision + 1, [...slots.where((s) => s.kind != slot.kind), slot]);

  Future<Uint8List> unlock(SlotKind kind, String secret) async {
    for (final s in slots) {
      if (s.kind == kind) return s.open(secret, id);
    }
    throw const CannotOpenVault();
  }

  Map<String, dynamic> toJson() => {
        'format': _format,
        'version': _version,
        'id': id,
        'revision': revision,
        'slots': slots.map((s) => s.toJson()).toList(),
      };
}

/// A whole locked vault, as it is saved and sent.
class SealedVault {
  const SealedVault(this.header, this.data);
  final VaultHeader header;
  final Uint8List data;

  // The locks are part of what AES-GCM checks, so nobody can swap an old lock back in.
  static String _context(VaultHeader h) => jsonEncode(h.toJson());

  static Future<SealedVault> seal(VaultHeader header, Uint8List key, Object? content) async =>
      SealedVault(header, await _seal(key, utf8.encode(jsonEncode(content)), _context(header)));

  Future<Object?> open(Uint8List key) async =>
      jsonDecode(utf8.decode(await _open(key, data, _context(header))));

  String encode() => jsonEncode({...header.toJson(), 'data': base64Encode(data)});

  factory SealedVault.decode(String text) {
    try {
      final j = jsonDecode(text) as Map<String, dynamic>;
      if (j['format'] != _format) throw const FormatException('format');
      if ((j['version'] as int) > _version) {
        throw const NotAVault('This vault was saved by a newer NovaVault. Update the app.');
      }
      return SealedVault(
        VaultHeader(
          j['id'] as String,
          j['revision'] as int,
          [for (final s in j['slots'] as List) VaultSlot.fromJson(s as Map<String, dynamic>)],
        ),
        base64Decode(j['data'] as String),
      );
    } on NotAVault {
      rethrow;
    } catch (_) {
      throw const NotAVault('The vault file is damaged.');
    }
  }
}

String newVaultId() => base64UrlEncode(randomBytes(12));

/// Makes the locks of a new vault.
Future<({Uint8List key, VaultHeader header, String code})> newVault(
    {required Uint8List key, required String id, String? password}) async {
  final code = RecoveryCode.create();
  final header = VaultHeader(id, 1, [
    if (password != null) await VaultSlot.make(SlotKind.password, password, key, id),
    await VaultSlot.make(SlotKind.recovery, code, key, id),
  ]);
  return (key: key, header: header, code: code);
}

/// 120 random bits as 24 letters and digits. I, L, O and U are left out, so it is easy to copy.
class RecoveryCode {
  static const _letters = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

  static String create() {
    final text = List.generate(24, (_) => _letters[_random.nextInt(32)]).join();
    return [for (var i = 0; i < 24; i += 4) text.substring(i, i + 4)].join('-');
  }

  static List<int>? read(String typed) {
    final text = typed
        .toUpperCase()
        .replaceAll(RegExp(r'[\s-]'), '')
        .replaceAll('O', '0')
        .replaceAll(RegExp('[IL]'), '1');
    if (text.length != 24 || text.split('').any((c) => !_letters.contains(c))) return null;
    return ascii.encode(text);
  }
}
