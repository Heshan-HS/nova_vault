import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/vault_item.dart';
import 'auth_sync_service.dart';
import 'device_key_store.dart';
import 'google_auth_migration_parser.dart';
import 'security_auth_service.dart';
import 'vault_crypto.dart';

class VaultService extends ChangeNotifier {
  static final VaultService _instance = VaultService._internal();
  factory VaultService() => _instance;
  VaultService._internal();

  List<VaultItem> _items = [];
  VaultItem? _selectedItem;
  String _activeNav = 'all';
  String? _selectedFolder;
  String _selectedFilterChip = 'All';
  String _searchQuery = '';

  /// The vault key. It is in memory only while the vault is open.
  Uint8List? _key;
  VaultHeader? _header;

  /// Whose vault is open: a Google address, or [_local] when nobody is signed in.
  String _scope = _local;
  static const _local = 'local';

  /// A vault of the same Google account that has another key. It waits for its password.
  SealedVault? _waiting;
  String? _recoveryCode;
  bool _openedByCode = false;
  bool _legacy = false;
  bool _hasPasswordSlot = false;
  int _edits = 0;
  String? _problem;
  bool _securitySetupDone = false;
  bool _lockEnabled = true;
  bool _biometricEnabled = false;
  bool _hasMasterPassword = false;
  bool _canUseDeviceLock = false;
  bool _hasPendingSync = false;
  bool _customOrderEnabled = false;
  List<String> _deletedIds = [];

  List<VaultItem> get items => _items;
  VaultItem? get selectedItem => _selectedItem;
  String get activeNav => _activeNav;
  String? get selectedFolder => _selectedFolder;
  String get selectedFilterChip => _selectedFilterChip;
  String get searchQuery => _searchQuery;
  bool get isLocked => _key == null;

  /// Another key is needed before this Google account can be shown.
  bool get isWaitingForKey => _waiting != null;
  bool get waitingHasPassword => _waiting?.header.hasPassword ?? false;

  /// Show this once. The app keeps no copy of it.
  String? get recoveryCodeToShow => _recoveryCode;

  /// True after the recovery code was used, so a new password needs no old one.
  bool get canReplacePassword => !_hasPasswordSlot || _openedByCode;
  VaultHeader? get header => _header;
  int get edits => _edits;
  bool get canTurnOffDeviceUnlock => _hasPasswordSlot;
  bool get hasOldData => _legacy;

  /// Why the vault on this device cannot be read. The file is left alone.
  String? get problem => _problem;
  bool get securitySetupDone => _securitySetupDone;
  bool get lockEnabled => _lockEnabled;
  bool get biometricEnabled => _biometricEnabled;
  bool get hasMasterPassword => _hasMasterPassword;
  bool get canUseDeviceLock => _canUseDeviceLock;
  bool get hasPendingSync => _hasPendingSync;
  List<String> get deletedIds => List.unmodifiable(_deletedIds);

  // Counters
  int get totalItems => _items.length;
  int get favouritesCount => _items.where((i) => i.favourite).length;
  int get loginsCount => _items.where((i) => i.category == 'login').length;
  int get cardsCount => _items.where((i) => i.category == 'card').length;
  int get notesCount => _items.where((i) => i.category == 'note').length;
  int get identitiesCount => _items.where((i) => i.category == 'identity').length;
  int get serversCount => _items.where((i) => i.category == 'server').length;

  int countForFolder(String folder) => _items.where((i) => i.folder.toLowerCase() == folder.toLowerCase()).length;

  int get weakPasswordsCount => _items.where((i) => i.category == 'login' && i.strength < 60).length;

  int get vaultHealthScore {
    final logins = _items.where((i) => i.category == 'login').toList();
    if (logins.isEmpty) return 100;
    final totalScore = logins.fold<int>(0, (sum, i) => sum + i.strength);
    return (totalScore / logins.length).round().clamp(0, 100);
  }

  /// Filtered items list with Starred (Favorite) items prioritized at the top
  List<VaultItem> get filteredItems {
    final list = _items.where((item) {
      // 1. Navigation category
      if (_selectedFolder != null) {
        if (item.folder.toLowerCase() != _selectedFolder!.toLowerCase()) return false;
      } else {
        if (_activeNav == 'favorites' && !item.favourite) return false;
        if (_activeNav == 'logins' && item.category != 'login') return false;
        if (_activeNav == 'cards' && item.category != 'card') return false;
        if (_activeNav == 'notes' && item.category != 'note') return false;
        if (_activeNav == 'identities' && item.category != 'identity') return false;
        if (_activeNav == 'servers' && item.category != 'server') return false;
      }

      // 2. Chip filter
      if (_selectedFilterChip == 'Logins' && item.category != 'login') return false;
      if (_selectedFilterChip == 'Cards' && item.category != 'card') return false;
      if (_selectedFilterChip == 'Weak' && item.strength >= 60) return false;

      // 3. Search query
      if (_searchQuery.isNotEmpty) {
        final q = _searchQuery.toLowerCase();
        final matchName = item.name.toLowerCase().contains(q);
        final matchUser = item.username.toLowerCase().contains(q);
        final matchUrl = item.url.toLowerCase().contains(q);
        final matchTags = item.tags.any((t) => t.toLowerCase().contains(q));
        if (!matchName && !matchUser && !matchUrl && !matchTags) return false;
      }

      return true;
    }).toList();

    // Prioritize Starred (Favorite) items to the top unless user set a custom order
    if (!_customOrderEnabled) {
      list.sort((a, b) {
        if (a.favourite && !b.favourite) return -1;
        if (!a.favourite && b.favourite) return 1;
        return 0;
      });
    }

    return list;
  }

  static String _vaultKeyName(String scope) => 'nv_vault2_$scope';
  static String _deviceKeyName(String vaultId) => 'nv_device_key_$vaultId';
  static String scopeOf(String email) =>
      email.trim().isEmpty ? _local : email.trim().toLowerCase();

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _canUseDeviceLock = await SecurityAuthService.canAuthenticateDevice();

    final signedIn = prefs.getBool('nv_is_logged_in') ?? false;
    _scope = scopeOf(signedIn ? prefs.getString('nv_user_email') ?? '' : '');
    _legacy = _legacyKeys(prefs).isNotEmpty;
    _problem = null;
    if (_legacy && !(prefs.getBool('nv_move_done') ?? false)) {
      // A move was cut short. The old data is still complete, so it starts again.
      for (final k in prefs.getKeys().where((k) => k.startsWith('nv_vault2_')).toList()) {
        await prefs.remove(k);
      }
    }
    try {
      _header = _readSaved(prefs)?.header;
    } on NotAVault catch (e) {
      _header = null;
      _problem = e.reason;
      _securitySetupDone = true;
      notifyListeners();
      return;
    }

    _lockEnabled = prefs.getBool('nv_lock_enabled') ?? true;
    _biometricEnabled = prefs.getBool('nv_biometric_enabled') ?? false;
    _updateHasPassword(prefs);
    // Old data opens the way it did before. When nothing can open it, setup comes first.
    _securitySetupDone = _header != null ||
        (_legacy &&
            (!_lockEnabled || _hasMasterPassword || (_biometricEnabled && _canUseDeviceLock)));
    _items = [];
    _selectedItem = null;

    if (_securitySetupDone && !_lockEnabled) {
      try {
        if (_header != null) {
          await _openWithDevice(askUser: false);
        } else {
          await _moveOldData(password: _oldPasswordIfStrong(prefs));
        }
      } catch (_) {
        // The unlock screen asks for the password or the recovery code instead.
      }
    }
    notifyListeners();
  }

  void _updateHasPassword(SharedPreferences prefs) {
    _hasPasswordSlot = _header?.hasPassword ?? false;
    _hasMasterPassword =
        _header != null ? _hasPasswordSlot : (prefs.getString('nv_master_password') ?? '').isNotEmpty;
  }

  /// The vault of this account, or the local one when sign-in was cut short.
  SealedVault? _readSaved(SharedPreferences prefs, [String? scope]) {
    final text = prefs.getString(_vaultKeyName(scope ?? _scope)) ??
        (scope == null ? prefs.getString(_vaultKeyName(_local)) : null);
    return text == null ? null : SealedVault.decode(text);
  }

  // ---------------------------------------------------------------- old, unprotected data

  /// What versions up to 1.0.3 left on this device as plain text.
  List<String> _legacyKeys(SharedPreferences prefs) => prefs
      .getKeys()
      .where((k) =>
          k == 'nv_master_password' ||
          k == 'nv_cloud_sync_cache' ||
          k.startsWith('nv_vault_items'))
      .toList();

  List<VaultItem> _parse(Object? list) =>
      [for (final e in list as List) VaultItem.fromJson(e as Map<String, dynamic>)];

  String _scopeOfOldKey(String k) =>
      k.startsWith('nv_vault_items_') ? scopeOf(k.substring(15)) : _scope;

  String? _oldPasswordIfStrong(SharedPreferences prefs) {
    final saved = prefs.getString('nv_master_password') ?? '';
    return isStrongEnough(saved) ? saved : null;
  }

  /// Encrypts everything the old versions saved, checks that it opens again, and only then
  /// removes the plain text. If anything fails, the old data stays as it was.
  Future<void> _moveOldData({String? password}) async {
    final prefs = await SharedPreferences.getInstance();
    final legacy = _legacyKeys(prefs);
    final old = <String, List<VaultItem>>{};
    // The copies that belong to an account are the newer ones, so they go first.
    for (final k in legacy.where((k) => k.startsWith('nv_vault_items')).toList()
      ..sort((a, b) => b.length.compareTo(a.length))) {
      final text = prefs.getString(k) ?? '';
      if (text.trim().isEmpty) continue;
      final scope = _scopeOfOldKey(k);
      final list = old[scope] ??= [];
      final ids = list.map((i) => i.id).toSet();
      list.addAll(_parse(jsonDecode(text)).where((i) => !ids.contains(i.id)));
    }
    await prefs.setBool('nv_recovery_shown', false);
    await prefs.setBool('nv_move_done', false);
    final key = randomBytes(32), id = newVaultId();
    try {
      // First, because Android accepts the key only for seconds after the fingerprint.
      await _saveDeviceKey(id, key);
    } catch (_) {
      // Without a password this key is the only way in, so nothing may change.
      if (password == null) rethrow;
      _biometricEnabled = false;
      await prefs.setBool('nv_biometric_enabled', false);
    }
    final made = await newVault(key: key, id: id, password: password);
    old.putIfAbsent(_scope, () => []);
    for (final e in old.entries) {
      final text = (await SealedVault.seal(
              made.header, made.key, e.value.map((i) => i.toJson()).toList()))
          .encode();
      final back = _parse(await SealedVault.decode(text).open(made.key));
      if (jsonEncode(back) != jsonEncode(e.value) ||
          !await prefs.setString(_vaultKeyName(e.key), text)) {
        throw StateError('The vault could not be saved');
      }
    }
    _key = made.key;
    _header = made.header;
    _recoveryCode = made.code;
    await prefs.setBool('nv_move_done', true);
    for (final k in legacy) {
      await prefs.remove(k);
    }
    _legacy = false;
    _updateHasPassword(prefs);
    await _openScope();
  }

  /// Plain text beside a finished vault: the app was closed during clean-up, or an old
  /// version was used again. Anything new in it joins the vault.
  Future<void> _takeLeftovers(SharedPreferences prefs) async {
    for (final k in _legacyKeys(prefs)) {
      if (k.startsWith('nv_vault_items')) {
        final text = prefs.getString(k) ?? '';
        final scope = _scopeOfOldKey(k);
        final saved = _readSaved(prefs, scope);
        if (saved != null && saved.header.id != _header!.id) continue;
        final items = saved == null ? <VaultItem>[] : _parse(await saved.open(_key!));
        final ids = items.map((i) => i.id).toSet();
        if (text.trim().isNotEmpty) {
          items.addAll(_parse(jsonDecode(text)).where((i) => !ids.contains(i.id)));
        }
        final sealed = await SealedVault.seal(
            _header!, _key!, items.map((i) => i.toJson()).toList());
        if (!await prefs.setString(_vaultKeyName(scope), sealed.encode())) continue;
      }
      await prefs.remove(k);
    }
    _legacy = _legacyKeys(prefs).isNotEmpty;
  }

  // ---------------------------------------------------------------- opening

  /// Keeps the vault key on the device when a fingerprint, or nothing at all, must open it.
  Future<void> _saveDeviceKey([String? id, Uint8List? key]) async {
    final prefs = await SharedPreferences.getInstance();
    final name = _deviceKeyName(id ?? _header!.id);
    if (_lockEnabled && !_biometricEnabled) {
      await prefs.remove(name);
      return;
    }
    await prefs.setString(
        name, await DeviceKeyStore.instance.lock(key ?? _key!, askUser: _lockEnabled));
  }

  Future<void> _openWithDevice({required bool askUser}) async {
    final prefs = await SharedPreferences.getInstance();
    final box = prefs.getString(_deviceKeyName(_header!.id));
    if (box == null) throw DeviceKeyLost();
    await _openedWith(await DeviceKeyStore.instance.unlock(box, askUser: askUser));
  }

  Future<void> _openedWith(Uint8List key, {bool byCode = false}) async {
    final prefs = await SharedPreferences.getInstance();
    // Throws when the key does not fit, before anything here changes.
    await _readSaved(prefs)!.open(key);
    _key = key;
    _openedByCode = byCode;
    if (!(prefs.getBool('nv_recovery_shown') ?? true)) await _makeRecoveryCode();
    if (_legacy) await _takeLeftovers(prefs);
    await _openScope();
  }

  /// Shows the items of [_scope]. Items made before signing in move into the account.
  Future<void> _openScope() async {
    final prefs = await SharedPreferences.getInstance();
    _hasPendingSync = prefs.getBool('nv_pending_sync_$_scope') ?? false;
    _customOrderEnabled = prefs.getBool('nv_custom_order_$_scope') ?? false;
    _deletedIds = prefs.getStringList('nv_deleted_ids_$_scope') ?? [];
    _waiting = null;

    var items = <VaultItem>[];
    final saved = _readSaved(prefs, _scope);
    if (saved != null) {
      if (saved.header.id != _header!.id) {
        _waiting = saved;
        _items = [];
        _selectedItem = null;
        notifyListeners();
        return;
      }
      items = _parse(await saved.open(_key!));
      if (saved.header.revision > _header!.revision) _header = saved.header;
    }
    var moved = false;
    if (_scope != _local) {
      final local = _readSaved(prefs, _local);
      if (local != null && local.header.id == _header!.id) {
        final ids = items.map((i) => i.id).toSet();
        final more = _parse(await local.open(_key!)).where((i) => !ids.contains(i.id)).toList();
        items = [...more, ...items];
        moved = true;
        if (more.isNotEmpty) await _markPending();
      }
    }
    _items = [
      for (final i in items)
        i.copyWith(
          tags: i.tags.where((t) => t.toLowerCase() != 'imported').toList(),
          createdAt: i.createdAt.toLowerCase() == 'imported' ? 'Recently' : i.createdAt,
        ),
    ];
    _updateHasPassword(prefs);
    final newLock = saved != null && _header!.revision > saved.header.revision;
    if (newLock) await _markPending();
    if (saved == null || moved || newLock) {
      await _save();
      if (moved) await prefs.remove(_vaultKeyName(_local));
    }
    final visible = filteredItems;
    _selectedItem = visible.isNotEmpty ? visible.first : null;
    notifyListeners();
  }

  /// Called after Google sign-in.
  Future<void> loadForUser(String email) async {
    if (_key == null) return;
    await _saving;
    _scope = scopeOf(email);
    await _openScope();
  }

  /// Called after sign-out. The items of the account stay on this device, encrypted.
  Future<void> leaveAccount() async {
    await _saving;
    final prefs = await SharedPreferences.getInstance();
    final account = _scope;
    final back = _waiting != null && _items.isNotEmpty && account != _local;
    _scope = _local;
    if (back) {
      // Sign-in was cancelled at the password, so the items of this device go back.
      await _save();
      await prefs.remove(_vaultKeyName(account));
    }
    _waiting = null;
    _items = [];
    _selectedItem = null;
    if (_key != null) {
      await _openScope();
      // Items made on this device earlier, under another key.
      if (_waiting != null) {
        _header = _waiting!.header;
        _waiting = null;
        _forgetKey();
      }
    }
    notifyListeners();
  }

  /// Google Drive has a vault for this account that another device made.
  void waitForKey(SealedVault vault) {
    _waiting = vault;
    notifyListeners();
  }

  /// Opens the vault that [waitForKey] found, and adds the items of this device to it.
  Future<void> openWaiting(SlotKind kind, String secret) async {
    final waiting = _waiting!;
    final key = await waiting.header.unlock(kind, secret);
    final theirs = _parse(await waiting.open(key));
    final ids = theirs.map((i) => i.id).toSet();
    final mine = _items.where((i) => !ids.contains(i.id)).toList();
    _key = key;
    _header = waiting.header;
    _waiting = null;
    _openedByCode = kind == SlotKind.recovery;
    _items = [...mine, ...theirs];
    _recoveryCode = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('nv_recovery_shown', true);
    _updateHasPassword(prefs);
    if (_lockEnabled && !_hasPasswordSlot && !_biometricEnabled) {
      // That vault has no password. Use the screen lock instead, where there is one.
      _lockEnabled = _biometricEnabled = _canUseDeviceLock;
      await prefs.setBool('nv_lock_enabled', _lockEnabled);
      await prefs.setBool('nv_biometric_enabled', _biometricEnabled);
    }
    try {
      if (_biometricEnabled &&
          !await SecurityAuthService.authenticateDevice(
            title: 'Keep Device Unlock',
            subtitle: 'Verify once more for this vault',
          )) {
        throw DeviceKeyLost();
      }
      await _saveDeviceKey();
    } catch (_) {
      // Android wants a fresh fingerprint. The password or the code still opens the vault.
      _biometricEnabled = false;
      await prefs.setBool('nv_biometric_enabled', false);
    }
    await _markPending();
    await _save();
    _selectedItem = filteredItems.isNotEmpty ? filteredItems.first : null;
    notifyListeners();
    AuthSyncService().syncNow();
  }

  // ---------------------------------------------------------------- saving

  Future<void> setAllItems(List<VaultItem> newItems, {bool syncToCloud = true}) async {
    _items = newItems;
    final visibleList = filteredItems;
    final selected = _selectedItem?.id;
    _selectedItem = visibleList.where((i) => i.id == selected).firstOrNull ??
        (visibleList.isNotEmpty ? visibleList.first : null);
    await _saveToStorage(syncToCloud: syncToCloud);
    notifyListeners();
  }

  /// [edits] is the value from before the upload, so a change made meanwhile is sent later.
  Future<void> markSynced(int edits) async {
    if (edits != _edits || _scope == _local) return;
    _hasPendingSync = false;
    _deletedIds = [];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('nv_pending_sync_$_scope', false);
    await prefs.remove('nv_deleted_ids_$_scope');
  }

  Future<void> _markPending() async {
    _edits++;
    if (_scope == _local) return;
    _hasPendingSync = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('nv_pending_sync_$_scope', true);
  }

  Future<SealedVault> sealItems(List<VaultItem> items) =>
      SealedVault.seal(_header!, _key!, items.map((i) => i.toJson()).toList());

  Future<List<VaultItem>> openItems(SealedVault vault) async => _parse(await vault.open(_key!));

  /// The password was changed on another device, so this device takes the new lock.
  Future<void> adoptHeader(VaultHeader newer) async {
    if (newer.id != _header!.id || newer.revision <= _header!.revision) return;
    _header = newer;
    _updateHasPassword(await SharedPreferences.getInstance());
    await _save();
  }

  Future<void> _saving = Future.value();

  /// Saves one after the other, so an old state never lands on top of a newer one.
  Future<void> _save() {
    final header = _header!, key = _key!, scope = _scope;
    final items = _items.map((i) => i.toJson()).toList();
    final job = _saving.catchError((_) {}).then((_) async {
      final text = (await SealedVault.seal(header, key, items)).encode();
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(_vaultKeyName(scope), text)) {
        throw StateError('The vault could not be saved');
      }
    });
    _saving = job;
    return job;
  }

  Future<void> _saveToStorage({bool syncToCloud = true, String? deletedId}) async {
    if (_key == null) return;
    if (syncToCloud) {
      await _markPending();
      if (deletedId != null && _scope != _local && !_deletedIds.contains(deletedId)) {
        _deletedIds = [..._deletedIds, deletedId];
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('nv_deleted_ids_$_scope', _deletedIds);
      }
    }
    await _save();
    if (syncToCloud) AuthSyncService().syncNow();
  }

  void selectItem(VaultItem item) {
    _selectedItem = item;
    notifyListeners();
  }

  void setActiveNav(String nav) {
    _activeNav = nav;
    _selectedFolder = null;
    final list = filteredItems;
    if (list.isNotEmpty && (_selectedItem == null || !list.contains(_selectedItem))) {
      _selectedItem = list.first;
    }
    notifyListeners();
  }

  void setSelectedFolder(String? folder) {
    _selectedFolder = folder;
    final list = filteredItems;
    if (list.isNotEmpty && (_selectedItem == null || !list.contains(_selectedItem))) {
      _selectedItem = list.first;
    }
    notifyListeners();
  }

  void setFilterChip(String chip) {
    _selectedFilterChip = chip;
    final list = filteredItems;
    if (list.isNotEmpty && (_selectedItem == null || !list.contains(_selectedItem))) {
      _selectedItem = list.first;
    }
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    final list = filteredItems;
    if (list.isNotEmpty && (_selectedItem == null || !list.contains(_selectedItem))) {
      _selectedItem = list.first;
    }
    notifyListeners();
  }

  Future<void> addItem(VaultItem item) async {
    _items.insert(0, item);
    _selectedItem = item;
    await _saveToStorage();
    notifyListeners();
  }

  /// Reorders items in [_items] matching a drag-and-drop move in [visibleList]
  Future<void> reorderFilteredItems(
    int oldIndex,
    int newIndex,
    List<VaultItem> visibleList,
  ) async {
    if (oldIndex < 0 || oldIndex >= visibleList.length) return;
    if (newIndex > oldIndex) newIndex -= 1;
    if (newIndex < 0 || newIndex >= visibleList.length || oldIndex == newIndex) {
      return;
    }

    final movedItem = visibleList[oldIndex];
    final targetId = visibleList[newIndex].id;

    _items.removeWhere((i) => i.id == movedItem.id);
    final targetIdx = _items.indexWhere((i) => i.id == targetId);
    if (targetIdx == -1) {
      _items.insert(0, movedItem);
    } else if (oldIndex < newIndex) {
      _items.insert(targetIdx + 1, movedItem);
    } else {
      _items.insert(targetIdx, movedItem);
    }

    _customOrderEnabled = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('nv_custom_order_$_scope', true);
    } catch (_) {}

    await _saveToStorage();
    notifyListeners();
  }

  Future<void> updateItem(VaultItem updated) async {
    final idx = _items.indexWhere((i) => i.id == updated.id);
    if (idx != -1) {
      _items[idx] = updated;
      if (_selectedItem?.id == updated.id) {
        _selectedItem = updated;
      }
      await _saveToStorage();
      notifyListeners();
    }
  }

  Future<void> deleteItem(String id) async {
    _items.removeWhere((i) => i.id == id);
    if (_selectedItem?.id == id) {
      _selectedItem = _items.isNotEmpty ? _items.first : null;
    }
    await _saveToStorage(deletedId: id);
    notifyListeners();
  }

  Future<void> toggleFavourite(String id) async {
    final idx = _items.indexWhere((i) => i.id == id);
    if (idx != -1) {
      final current = _items[idx];
      final updated = current.copyWith(favourite: !current.favourite);
      _items[idx] = updated;
      if (_selectedItem?.id == id) {
        _selectedItem = updated;
      }
      await _saveToStorage();
      notifyListeners();
    }
  }

  /// Remembers what was removed, so the next sync does not bring it back.
  Future<void> _rememberRemoved() async {
    if (_scope == _local) return;
    _deletedIds = {..._deletedIds, ..._items.map((i) => i.id)}.toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('nv_deleted_ids_$_scope', _deletedIds);
  }

  Future<void> clearAllItems() async {
    await _rememberRemoved();
    _items.clear();
    _selectedItem = null;
    await _saveToStorage();
    notifyListeners();
  }

  Future<void> resetToDemoItems() async {
    await _rememberRemoved();
    _items = MockVaultData.getInitialItems();
    _selectedItem = _items.first;
    await _saveToStorage();
    notifyListeners();
  }

  Future<void> setTotpSecret(String id, String secret) async {
    final idx = _items.indexWhere((i) => i.id == id);
    if (idx != -1) {
      final updated = _items[idx].copyWith(hasTotp: true, totpSecret: secret.trim());
      _items[idx] = updated;
      if (_selectedItem?.id == id) {
        _selectedItem = updated;
      }
      await _saveToStorage();
      notifyListeners();
    }
  }

  Future<void> removeTotp(String id) async {
    final idx = _items.indexWhere((i) => i.id == id);
    if (idx != -1) {
      final updated = _items[idx].copyWith(hasTotp: false, totpSecret: '');
      _items[idx] = updated;
      if (_selectedItem?.id == id) {
        _selectedItem = updated;
      }
      await _saveToStorage();
      notifyListeners();
    }
  }

  /// Batch imports 2FA accounts from Google Authenticator export.
  /// Matches against existing vault items by username / email or issuer name.
  /// If no match is found, creates a new vault item for the 2FA account.
  Future<int> batchApplyTotp(List<GoogleAuthAccount> accounts) async {
    int count = 0;
    for (final acc in accounts) {
      final accNameClean = acc.name.toLowerCase().trim();
      final accIssuerClean = acc.issuer.toLowerCase().trim();
      final cleanAcc = acc.cleanAccountName.toLowerCase().trim();

      int targetIdx = _items.indexWhere((item) {
        final user = item.username.toLowerCase().trim();
        final name = item.name.toLowerCase().trim();
        if (cleanAcc.isNotEmpty && (user == cleanAcc || name == cleanAcc)) return true;
        if (accNameClean.isNotEmpty && (user == accNameClean || name == accNameClean)) return true;
        if (accIssuerClean.isNotEmpty && (name.contains(accIssuerClean) || user.contains(accIssuerClean))) return true;
        if (user.isNotEmpty && (cleanAcc.contains(user) || accNameClean.contains(user))) return true;
        return false;
      });

      if (targetIdx != -1) {
        _items[targetIdx] = _items[targetIdx].copyWith(hasTotp: true, totpSecret: acc.secret);
        count++;
      } else {
        // Create new item for this 2FA account
        final newItem = VaultItem(
          id: 'nv_totp_${DateTime.now().millisecondsSinceEpoch}_$count',
          name: acc.displayTitle,
          category: 'login',
          username: acc.cleanAccountName,
          password: '',
          folder: 'Personal',
          tags: ['2FA', 'Google-Auth'],
          hasTotp: true,
          totpSecret: acc.secret,
          createdAt: 'Imported 2FA',
        );
        _items.add(newItem);
        count++;
      }
    }
    if (_selectedItem != null) {
      final idx = _items.indexWhere((i) => i.id == _selectedItem!.id);
      if (idx != -1) _selectedItem = _items[idx];
    }
    await _saveToStorage();
    notifyListeners();
    return count;
  }

  // Lock / Unlock & Security Setup
  void lock() {
    if (!_lockEnabled) return;
    _forgetKey();
    notifyListeners();
  }

  void _forgetKey() {
    // A save that is still running holds its own reference and finishes first.
    final key = _key;
    _saving.whenComplete(() => key?.fillRange(0, key.length, 0)).ignore();
    _key = null;
    _items = [];
    _selectedItem = null;
    _searchQuery = '';
    _waiting = null;
    _openedByCode = false;
  }

  Future<bool> unlock(String password) async {
    if (!_hasMasterPassword) return false;
    if (_header == null) {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('nv_master_password') ?? '';
      if (cleanPassword(password) != cleanPassword(saved)) return false;
      if (!isStrongEnough(password)) {
        // The old password is too short to protect a file on Google Drive.
        _securitySetupDone = false;
        notifyListeners();
        return true;
      }
      await _moveOldData(password: password);
    } else {
      try {
        await _openedWith(await _header!.unlock(SlotKind.password, password));
      } on CannotOpenVault {
        return false;
      }
    }
    _syncSoon();
    return true;
  }

  Future<bool> unlockWithRecoveryCode(String code) async {
    if (_header == null) return false;
    try {
      await _openedWith(await _header!.unlock(SlotKind.recovery, code), byCode: true);
    } on CannotOpenVault {
      return false;
    }
    _syncSoon();
    return true;
  }

  /// Call just after the system accepted a fingerprint, pattern or PIN.
  Future<void> unlockWithBiometrics() async {
    if (_header == null) {
      final prefs = await SharedPreferences.getInstance();
      final password = _oldPasswordIfStrong(prefs);
      if (_hasMasterPassword && password == null) {
        _securitySetupDone = false;
        notifyListeners();
        return;
      }
      await _moveOldData(password: password);
    } else {
      await _openWithDevice(askUser: true);
    }
    _syncSoon();
  }

  void _syncSoon() {
    final sync = AuthSyncService();
    if (sync.isLoggedIn && !isLocked && !isWaitingForKey) sync.syncWithGoogleDrive();
  }

  static const minPasswordLength = 10;
  static bool isStrongEnough(String password) =>
      cleanPassword(password).length >= minPasswordLength;

  /// Makes the vault, or moves the vault of an old version into an encrypted one.
  Future<void> completeSecuritySetup({
    required bool lockEnabled,
    required bool biometricEnabled,
    String? masterPassword,
  }) async {
    if (masterPassword != null && !isStrongEnough(masterPassword)) {
      throw ArgumentError('The master password is too short');
    }
    if (_header != null) throw StateError('This device already has a vault');
    final prefs = await SharedPreferences.getInstance();
    final lockBefore = _lockEnabled, biometricBefore = _biometricEnabled;
    _lockEnabled = lockEnabled;
    _biometricEnabled = lockEnabled && biometricEnabled;
    await prefs.setBool('nv_lock_enabled', _lockEnabled);
    await prefs.setBool('nv_biometric_enabled', _biometricEnabled);
    try {
      await _moveOldData(password: lockEnabled ? masterPassword : null);
    } catch (_) {
      _lockEnabled = lockBefore;
      _biometricEnabled = biometricBefore;
      await prefs.setBool('nv_lock_enabled', lockBefore);
      await prefs.setBool('nv_biometric_enabled', biometricBefore);
      rethrow;
    }
    await prefs.remove('nv_has_master_password');
    await prefs.setBool('nv_security_setup_done', true);
    _securitySetupDone = true;
    notifyListeners();
    _syncSoon();
  }

  /// Turning the lock on needs a password or a fingerprint. False when there is neither.
  Future<bool> setLockEnabled(bool enabled) async {
    if (enabled && !_hasPasswordSlot && !_biometricEnabled) return false;
    return _changeLock(enabled, enabled && _biometricEnabled);
  }

  Future<bool> setBiometricEnabled(bool enabled) async {
    if (!enabled && !_hasPasswordSlot) return false;
    return _changeLock(_lockEnabled || enabled, enabled);
  }

  Future<bool> _changeLock(bool lock, bool biometric) async {
    final before = (_lockEnabled, _biometricEnabled);
    _lockEnabled = lock;
    _biometricEnabled = biometric;
    try {
      await _saveDeviceKey();
    } catch (_) {
      _lockEnabled = before.$1;
      _biometricEnabled = before.$2;
      notifyListeners();
      return false;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('nv_lock_enabled', lock);
    await prefs.setBool('nv_biometric_enabled', biometric);
    notifyListeners();
    return true;
  }

  Future<bool> changeMasterPassword(String oldPwd, String newPwd) async {
    if (!isStrongEnough(newPwd)) return false;
    if (!canReplacePassword) {
      try {
        await _header!.unlock(SlotKind.password, oldPwd);
      } on CannotOpenVault {
        return false;
      }
    }
    final key = _key!;
    final slot = await VaultSlot.make(SlotKind.password, newPwd, key, _header!.id);
    _header = _header!.withSlot(slot);
    _openedByCode = false;
    _updateHasPassword(await SharedPreferences.getInstance());
    if (!_lockEnabled) await _changeLock(true, _biometricEnabled);
    await _replaceOldLocks();
    await _saveToStorage();
    notifyListeners();
    return true;
  }

  /// The older code stops working.
  Future<void> newRecoveryCode() async {
    await _makeRecoveryCode();
    await _replaceOldLocks();
    await _saveToStorage();
    notifyListeners();
  }

  /// An old password or code must not open any copy that is left: the vaults of other
  /// accounts on this device, or the older versions that Google Drive keeps.
  Future<void> _replaceOldLocks() async {
    final header = _header!, key = _key!;
    final prefs = await SharedPreferences.getInstance();
    for (final name in prefs.getKeys().where((k) => k.startsWith('nv_vault2_')).toList()) {
      final scope = name.substring('nv_vault2_'.length);
      if (scope != _local) await prefs.setBool(AuthSyncService.oldVersionsKey(scope), true);
      if (scope == _scope) continue;
      final saved = SealedVault.decode(prefs.getString(name)!);
      if (saved.header.id != header.id) continue;
      final sealed = await SealedVault.seal(header, key, await saved.open(key));
      if (!await prefs.setString(name, sealed.encode())) {
        throw StateError('The vault could not be saved');
      }
      if (scope != _local) await prefs.setBool('nv_pending_sync_$scope', true);
    }
  }

  Future<void> _makeRecoveryCode() async {
    final code = RecoveryCode.create();
    _header = _header!
        .withSlot(await VaultSlot.make(SlotKind.recovery, code, _key!, _header!.id));
    _recoveryCode = code;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('nv_recovery_shown', false);
  }

  /// The user wrote the code down.
  Future<void> recoveryCodeSaved() async {
    _recoveryCode = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('nv_recovery_shown', true);
    notifyListeners();
  }

  /// A new start of the app, for tests.
  @visibleForTesting
  Future<void> restart() async {
    await _saving.catchError((_) {});
    _forgetKey();
    _header = null;
    _recoveryCode = null;
    _edits = 0;
    await init();
  }
}
