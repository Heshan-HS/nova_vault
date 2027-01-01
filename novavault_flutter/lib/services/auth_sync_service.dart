import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/vault_item.dart';
import 'vault_crypto.dart';
import 'vault_service.dart';

class AuthSyncService extends ChangeNotifier {
  static final AuthSyncService _instance = AuthSyncService._internal();
  factory AuthSyncService() => _instance;
  AuthSyncService._internal();

  static const String defaultClientId = '838081552655-6m4uv2okmd2qent7sep0mqrabanc4hpi.apps.googleusercontent.com';
  static const String defaultClientSecret = String.fromEnvironment(
    'GOOGLE_CLIENT_SECRET',
    defaultValue: '',
  );
  static const String androidClientId = '838081552655-d8na33a1eb0kp6sblmeom9mp10if0a98.apps.googleusercontent.com';
  static const String androidRedirectUri = 'com.googleusercontent.apps.838081552655-d8na33a1eb0kp6sblmeom9mp10if0a98:/oauth2redirect';

  bool _isLoggedIn = false;
  String _userEmail = '';
  String _displayName = 'My Vault';
  String? _photoUrl;
  String? _accessToken;
  String? _refreshToken;
  String? _googleDriveFileId;
  String _syncStatus = 'Offline';
  DateTime _lastSyncTime = DateTime.now();
  bool _isSyncing = false;
  String _clientId = defaultClientId;
  String _clientSecret = defaultClientSecret;

  HttpServer? _loopbackServer;
  static const _oauthChannel = MethodChannel('com.novavault.novavault_flutter/oauth');

  @visibleForTesting
  Future<({int statusCode, String body})> Function(
      String url, String method, Map<String, String> headers, String? body)? httpForTests;

  Future<({int statusCode, String body})> _httpRequest(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final fake = httpForTests;
    if (fake != null) return fake(url, method, headers, body);
    if (Platform.isAndroid) {
      final res = await _oauthChannel.invokeMapMethod<String, dynamic>('nativeHttp', {
        'url': url,
        'method': method,
        'headers': headers,
        if (body != null) 'body': body,
      });
      return (
        statusCode: (res?['statusCode'] as int?) ?? 0,
        body: (res?['body'] as String?) ?? '',
      );
    }
    for (var attempt = 0; attempt < 2; attempt++) {
      final client = _createClient();
      try {
        final uri = Uri.parse(url);
        late http.Response r;
        if (method == 'POST') {
          r = await client.post(uri, headers: headers, body: body).timeout(const Duration(seconds: 15));
        } else if (method == 'PATCH') {
          r = await client.patch(uri, headers: headers, body: body).timeout(const Duration(seconds: 15));
        } else if (method == 'DELETE') {
          r = await client.delete(uri, headers: headers).timeout(const Duration(seconds: 15));
        } else {
          r = await client.get(uri, headers: headers).timeout(const Duration(seconds: 15));
        }
        return (statusCode: r.statusCode, body: r.body);
      } catch (e) {
        if (attempt == 1) rethrow;
        await Future.delayed(const Duration(milliseconds: 350));
      } finally {
        client.close();
      }
    }
    return (statusCode: 0, body: '');
  }

  /// Creates a standard HTTP client with timeout (Android uses nativeHttp).
  http.Client _createClient() {
    final ioClient = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    return IOClient(ioClient);
  }

  bool get isLoggedIn => _isLoggedIn;
  String get userEmail => _userEmail;
  String get displayName => _displayName;
  String? get photoUrl => _photoUrl;
  String? get accessToken => _accessToken;
  String get syncStatus => _syncStatus;
  DateTime get lastSyncTime => _lastSyncTime;
  bool get isSyncing => _isSyncing;
  String get clientId => _clientId;
  String get clientSecret => _clientSecret;
  bool get hasCustomClientId => _clientId.trim().isNotEmpty;

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _isLoggedIn = prefs.getBool('nv_is_logged_in') ?? false;
      _userEmail = prefs.getString('nv_user_email') ?? '';
      _displayName = prefs.getString('nv_display_name') ?? (_isLoggedIn ? 'Google User' : 'My Vault');
      _photoUrl = prefs.getString('nv_photo_url');
      _accessToken = prefs.getString('nv_access_token');
      _refreshToken = prefs.getString('nv_refresh_token');
      _googleDriveFileId = prefs.getString('nv_drive_file_id_${_userEmail.trim().toLowerCase()}');
      final savedId = prefs.getString('nv_google_client_id');
      _clientId = (savedId != null && savedId.isNotEmpty) ? savedId : defaultClientId;
      final savedSecret = prefs.getString('nv_google_client_secret');
      _clientSecret = (savedSecret != null && savedSecret.isNotEmpty) ? savedSecret : defaultClientSecret;

      final lastSyncStr = prefs.getString('nv_last_sync');
      if (lastSyncStr != null) {
        _lastSyncTime = DateTime.tryParse(lastSyncStr) ?? DateTime.now();
        _syncStatus = _isLoggedIn ? 'Synced' : 'Offline';
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setGoogleCredentials({required String clientId, String clientSecret = ''}) async {
    _clientId = clientId.trim().isNotEmpty ? clientId.trim() : defaultClientId;
    _clientSecret = clientSecret.trim().isNotEmpty ? clientSecret.trim() : defaultClientSecret;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('nv_google_client_id', _clientId);
      await prefs.setString('nv_google_client_secret', _clientSecret);
    } catch (_) {}
    notifyListeners();
  }

  /// 100% Real Production Google OAuth 2.0 with PKCE & Loopback Receiver
  Future<bool> startProductionGoogleOAuth({String? customClientId}) async {
    final activeClientId = (customClientId != null && customClientId.trim().isNotEmpty)
        ? customClientId.trim()
        : _clientId.trim();

    if (activeClientId.isEmpty) {
      _syncStatus = 'Google Client ID required';
      notifyListeners();
      return false;
    }

    _isSyncing = true;
    _syncStatus = 'Opening Google Sign-in...';
    notifyListeners();

    try {
      final codeVerifier = _generateCodeVerifier();
      final codeChallenge = _generateCodeChallenge(codeVerifier);

      if (Platform.isAndroid) {
        final completer = Completer<Map<String, String?>>();
        _oauthChannel.setMethodCallHandler((call) async {
          if (call.method == 'onOAuthCallback' && !completer.isCompleted) {
            final args = Map<String, dynamic>.from(call.arguments as Map);
            completer.complete({
              'code': args['code'] as String?,
              'error': args['error'] as String?,
            });
          }
        });

        final authUri = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
          'client_id': androidClientId,
          'redirect_uri': androidRedirectUri,
          'response_type': 'code',
          'scope': 'openid email profile https://www.googleapis.com/auth/drive.appdata',
          'code_challenge': codeChallenge,
          'code_challenge_method': 'S256',
          'prompt': 'select_account',
          'access_type': 'offline',
        });

        print('NV_OAUTH: launching default browser for Android OAuth');
        if (await canLaunchUrl(authUri)) {
          await launchUrl(authUri, mode: LaunchMode.externalApplication);
        } else {
          await launchUrl(authUri, mode: LaunchMode.platformDefault);
        }

        final callback = await completer.future.timeout(
          const Duration(minutes: 3),
          onTimeout: () => {'error': 'Sign-in timed out'},
        );

        final code = callback['code'];
        final error = callback['error'];
        if (error != null || code == null) {
          _isSyncing = false;
          _syncStatus = 'Google Sign-in failed: ${error ?? 'Cancelled'}';
          notifyListeners();
          return false;
        }

        return await _exchangeCodeAndSignIn(
          code: code,
          activeClientId: androidClientId,
          codeVerifier: codeVerifier,
          redirectUri: androidRedirectUri,
          includeSecret: false,
        );
      }

      // Desktop loopback server
      await _loopbackServer?.close(force: true);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _loopbackServer = server;
      final port = server.port;
      final redirectUri = 'http://127.0.0.1:$port/oauth2callback';

      final authUri = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': activeClientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': 'openid email profile https://www.googleapis.com/auth/drive.appdata',
        'code_challenge': codeChallenge,
        'code_challenge_method': 'S256',
        'prompt': 'select_account',
        'access_type': 'offline',
      });

      print('NV_OAUTH: listening on 127.0.0.1:$port');
      if (await canLaunchUrl(authUri)) {
        await launchUrl(authUri, mode: LaunchMode.externalApplication);
      } else {
        _isSyncing = false;
        _syncStatus = 'Could not open browser';
        notifyListeners();
        return false;
      }

      await for (final HttpRequest request in server) {
        final uri = request.uri;
        print('NV_OAUTH: incoming request ${uri.path}');

        if (uri.path == '/oauth2callback') {
          final code = uri.queryParameters['code'];
          final error = uri.queryParameters['error'];

          if (error != null || code == null) {
            request.response
              ..statusCode = HttpStatus.badRequest
              ..headers.contentType = ContentType.html
              ..write(_errorHtml(error ?? 'No authorization code returned'));
            await request.response.close();
            _isSyncing = false;
            _syncStatus = 'Google Sign-in failed: $error';
            notifyListeners();
            await server.close(force: true);
            return false;
          }

          final ok = await _exchangeCodeAndSignIn(
            code: code,
            activeClientId: activeClientId,
            codeVerifier: codeVerifier,
            redirectUri: redirectUri,
          );

          try {
            request.response
              ..statusCode = ok ? HttpStatus.ok : HttpStatus.badRequest
              ..headers.contentType = ContentType.html
              ..write(ok ? _successHtml(_displayName, _userEmail) : _errorHtml(_syncStatus));
            await request.response.close();
          } catch (_) {}

          await server.close(force: true);
          return ok;
        }
      }
      return false;
    } catch (e) {
      print('NV_OAUTH: error $e');
      _isSyncing = false;
      _syncStatus = 'Auth error: $e';
      notifyListeners();
      return false;
    }
  }

  Future<bool> _exchangeCodeAndSignIn({
    required String code,
    required String activeClientId,
    required String codeVerifier,
    required String redirectUri,
    bool includeSecret = true,
  }) async {
    print('NV_OAUTH: exchanging code for token...');
    final activeSecret = _clientSecret.isNotEmpty ? _clientSecret : defaultClientSecret;
    final formBody = Uri(queryParameters: {
      'client_id': activeClientId,
      if (includeSecret && activeSecret.isNotEmpty) 'client_secret': activeSecret,
      'code': code,
      'code_verifier': codeVerifier,
      'grant_type': 'authorization_code',
      'redirect_uri': redirectUri,
    }).query;

    final tokenResponse = await _httpRequest(
      'https://oauth2.googleapis.com/token',
      method: 'POST',
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: formBody,
    );
    print('NV_OAUTH: token response ${tokenResponse.statusCode}');

    if (tokenResponse.statusCode == 200) {
      final tokenData = jsonDecode(tokenResponse.body) as Map<String, dynamic>;
      final newAccessToken = tokenData['access_token'] as String;
      final newRefreshToken = tokenData['refresh_token'] as String?;

      final userinfoResponse = await _httpRequest(
        'https://www.googleapis.com/oauth2/v3/userinfo',
        headers: {'Authorization': 'Bearer $newAccessToken'},
      );

      String userEmail = 'user@gmail.com';
      String userName = 'Google User';
      String? photoUrl;

      if (userinfoResponse.statusCode == 200) {
        final userInfo = jsonDecode(userinfoResponse.body) as Map<String, dynamic>;
        userEmail = userInfo['email'] ?? userEmail;
        userName = userInfo['name'] ?? userName;
        photoUrl = userInfo['picture'];
      }

      _isLoggedIn = true;
      _userEmail = userEmail;
      _displayName = userName;
      _photoUrl = photoUrl;
      _accessToken = newAccessToken;
      _googleDriveFileId = null;
      if (newRefreshToken != null) _refreshToken = newRefreshToken;
      _lastSyncTime = DateTime.now();
      _syncStatus = 'Connected to Google Drive';
      _isSyncing = false;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('nv_is_logged_in', true);
      await prefs.setString('nv_user_email', _userEmail);
      await prefs.setString('nv_display_name', _displayName);
      if (_photoUrl != null) await prefs.setString('nv_photo_url', _photoUrl!);
      await prefs.setString('nv_access_token', newAccessToken);
      if (newRefreshToken != null) await prefs.setString('nv_refresh_token', newRefreshToken);
      _googleDriveFileId = prefs.getString('nv_drive_file_id_${_userEmail.trim().toLowerCase()}');

      await VaultService().loadForUser(_userEmail);
      await syncWithGoogleDrive();

      notifyListeners();
      return true;
    } else {
      _isSyncing = false;
      _syncStatus = 'Token exchange failed (${tokenResponse.statusCode})';
      notifyListeners();
      return false;
    }
  }

  /// Sends a local change to Google Drive.
  Future<void> syncNow() => syncWithGoogleDrive();

  /// Helper that adds Authorization header and automatically refreshes on 401
  Future<({int statusCode, String body})> _httpWithAuthRetry(
    String url, {
    String method = 'GET',
    Map<String, String>? extraHeaders,
    String? body,
  }) async {
    var headers = <String, String>{
      'Authorization': 'Bearer $_accessToken',
      ...?extraHeaders,
    };
    var res = await _httpRequest(url, method: method, headers: headers, body: body);
    if (res.statusCode == 401 && await _refreshAccessToken()) {
      headers = <String, String>{
        'Authorization': 'Bearer $_accessToken',
        ...?extraHeaders,
      };
      res = await _httpRequest(url, method: method, headers: headers, body: body);
    }
    return res;
  }

  /// Refreshes expired OAuth access token using stored refresh token
  Future<bool> _refreshAccessToken() async {
    if (_refreshToken == null || _refreshToken!.isEmpty) return false;
    final activeClientId = Platform.isAndroid
        ? androidClientId
        : (_clientId.isNotEmpty ? _clientId : defaultClientId);
    final activeSecret = Platform.isAndroid
        ? ''
        : (_clientSecret.isNotEmpty ? _clientSecret : defaultClientSecret);
    try {
      final body = Uri(queryParameters: {
        'client_id': activeClientId,
        if (activeSecret.isNotEmpty) 'client_secret': activeSecret,
        'refresh_token': _refreshToken!,
        'grant_type': 'refresh_token',
      }).query;
      final res = await _httpRequest(
        'https://oauth2.googleapis.com/token',
        method: 'POST',
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: body,
      );
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final newToken = data['access_token'] as String?;
        if (newToken != null && newToken.isNotEmpty) {
          _accessToken = newToken;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('nv_access_token', newToken);
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  Future<void>? _running;
  bool _again = false;

  /// Two-way sync. Only the encrypted vault leaves the device. One sync runs at a time, and
  /// a change made meanwhile starts one more.
  Future<void> syncWithGoogleDrive() {
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    return _running = _syncUntilDone().whenComplete(() => _running = null);
  }

  Future<void> _syncUntilDone() async {
    do {
      _again = false;
      await _syncOnce();
    } while (_again);
  }

  static const _files = 'https://www.googleapis.com/drive/v3/files';
  static const _uploads = 'https://www.googleapis.com/upload/drive/v3/files';
  /// Set while Drive may hold older versions that are readable, or open with an old lock.
  static String oldVersionsKey(String email) =>
      'nv_drive_has_plain_text_${email.trim().toLowerCase()}';

  String _pref(String name) => 'nv_${name}_${_userEmail.trim().toLowerCase()}';

  void _stop(String status) {
    _syncStatus = status;
    _isSyncing = false;
    notifyListeners();
  }

  Future<void> _syncOnce() async {
    final vault = VaultService();
    if (!_isLoggedIn || (_accessToken ?? '').isEmpty) return _stop('Not signed in');
    if (vault.isLocked) return _stop('Unlock the vault to sync');
    if (vault.isWaitingForKey) return _stop('Enter the password of this vault to sync');

    _isSyncing = true;
    _syncStatus = 'Syncing with Google Drive...';
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      final edits = vault.edits;

      // 1. Find the backup in the hidden app folder.
      var fileId = _googleDriveFileId ?? '';
      if (fileId.isEmpty) {
        final found = await _httpWithAuthRetry(
            '$_files?spaces=appDataFolder&q=name=%27novavault_vault.enc%27&fields=files(id,name)');
        if (found.statusCode != 200) return _stop(_reason(found.statusCode));
        final files = jsonDecode(found.body)['files'] as List<dynamic>? ?? [];
        if (files.isNotEmpty) await _rememberFile(files.first['id'] as String);
        fileId = _googleDriveFileId ?? '';
      }

      // 2. Read what the other devices saved. Nothing is written over a file that could not
      // be read.
      List<VaultItem>? theirs;
      var upload = true;
      if (fileId.isNotEmpty) {
        final down = await _httpWithAuthRetry('$_files/$fileId?alt=media');
        if (down.statusCode == 404) {
          _googleDriveFileId = null;
          await prefs.remove(_pref('drive_file_id'));
          fileId = '';
        } else if (down.statusCode != 200) {
          return _stop(_reason(down.statusCode));
        } else if (_isPlainList(down.body)) {
          // Versions up to 1.0.3 saved readable text. Take it over once. After that such a
          // file did not come from this app, so its items are ignored and it is replaced.
          await prefs.setBool(oldVersionsKey(_userEmail), true);
          if (!(prefs.getBool(_pref('drive_encrypted')) ?? false) && down.body.isNotEmpty) {
            theirs = [
              for (final e in jsonDecode(down.body) as List)
                VaultItem.fromJson(e as Map<String, dynamic>),
            ];
            if (theirs.isEmpty) theirs = null;
          }
        } else {
          final saved = SealedVault.decode(down.body);
          if (saved.header.id != vault.header!.id) {
            vault.waitForKey(saved);
            return _stop('Enter the password of this vault to sync');
          }
          theirs = await vault.openItems(saved);
          await vault.adoptHeader(saved.header);
          upload = vault.hasPendingSync || vault.header!.revision > saved.header.revision;
        }
      }

      if (vault.isLocked) return _stop('Unlock the vault to sync');

      // 3. Without changes here, the Drive copy is the newest one. Otherwise keep both.
      var items = List<VaultItem>.from(vault.items);
      if (theirs != null && edits == vault.edits) {
        if (!vault.hasPendingSync) {
          items = theirs;
          await vault.setAllItems(theirs, syncToCloud: false);
        } else {
          final ids = items.map((i) => i.id).toSet();
          final gone = vault.deletedIds.toSet();
          final more =
              theirs.where((t) => !ids.contains(t.id) && !gone.contains(t.id)).toList();
          if (more.isNotEmpty) {
            items = [...items, ...more];
            await vault.setAllItems(items, syncToCloud: false);
          }
        }
      }
      if (vault.isLocked) return _stop('Unlock the vault to sync');

      // 4. Encrypt here, then send.
      if (upload) {
        if (edits != vault.edits) {
          _again = true;
          return;
        }
        final sealed = (await vault.sealItems(items)).encode();
        final ({int statusCode, String body}) up;
        if (fileId.isNotEmpty) {
          up = await _httpWithAuthRetry('$_uploads/$fileId?uploadType=media',
              method: 'PATCH', extraHeaders: {'Content-Type': 'application/json'}, body: sealed);
        } else {
          final boundary = 'NovaVaultBoundary${DateTime.now().microsecondsSinceEpoch}';
          final about = jsonEncode({
            'name': 'novavault_vault.enc',
            'parents': ['appDataFolder'],
            'mimeType': 'application/json',
          });
          up = await _httpWithAuthRetry(
            '$_uploads?uploadType=multipart',
            method: 'POST',
            extraHeaders: {'Content-Type': 'multipart/related; boundary=$boundary'},
            body: '--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$about\r\n'
                '--$boundary\r\nContent-Type: application/json\r\n\r\n$sealed\r\n--$boundary--\r\n',
          );
        }
        if (up.statusCode != 200) return _stop(_reason(up.statusCode));
        if (fileId.isEmpty) await _rememberFile(jsonDecode(up.body)['id'] as String);
        await prefs.setBool(_pref('drive_encrypted'), true);
      }
      await vault.markSynced(edits);

      // 5. Drive keeps older versions of a file for weeks. Remove the ones that are readable
      // or open with an old password or code.
      final clean = !(prefs.getBool(oldVersionsKey(_userEmail)) ?? false) ||
          await _removeOldVersions();
      if (clean) await prefs.remove(oldVersionsKey(_userEmail));

      _lastSyncTime = DateTime.now();
      await prefs.setString('nv_last_sync', _lastSyncTime.toIso8601String());
      _stop(clean
          ? 'Synced with Google Drive (${items.length} items)'
          : 'Synced. Old versions on Drive are still to be removed');
    } on CannotOpenVault {
      _stop('The Drive copy was changed by something else. Nothing was overwritten');
    } on NotAVault catch (e) {
      _stop(e.reason);
    } catch (e) {
      _stop('Could not sync (${e.runtimeType})');
    }
  }

  bool _isPlainList(String body) => body.trim().isEmpty || body.trimLeft().startsWith('[');

  String _reason(int status) => switch (status) {
        401 => 'Session expired. Connect Google again',
        403 => 'Google Drive refused the request (403)',
        _ => 'Could not reach Google Drive ($status)',
      };

  Future<void> _rememberFile(String id) async {
    _googleDriveFileId = id;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pref('drive_file_id'), id);
  }

  /// True when only the newest, encrypted version is left.
  Future<bool> _removeOldVersions() async {
    final url = '$_files/$_googleDriveFileId/revisions';
    final list = await _httpWithAuthRetry('$url?pageSize=1000&fields=revisions(id,modifiedTime)');
    if (list.statusCode != 200) return false;
    final all = (jsonDecode(list.body)['revisions'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
      ..sort((a, b) =>
          (a['modifiedTime'] as String? ?? '').compareTo(b['modifiedTime'] as String? ?? ''));
    var ok = all.isNotEmpty;
    for (final r in all.take(all.length - 1)) {
      final gone = await _httpWithAuthRetry('$url/${r['id']}', method: 'DELETE');
      if (gone.statusCode != 204 && gone.statusCode != 200 && gone.statusCode != 404) ok = false;
    }
    return ok;
  }

  /// Sign out from Google Account
  Future<void> signOut() async {
    _isLoggedIn = false;
    _userEmail = '';
    _displayName = 'My Vault';
    _photoUrl = null;
    _accessToken = null;
    _refreshToken = null;
    _googleDriveFileId = null;
    _syncStatus = 'Offline';

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('nv_is_logged_in', false);
      await prefs.remove('nv_user_email');
      await prefs.remove('nv_display_name');
      await prefs.remove('nv_photo_url');
      await prefs.remove('nv_access_token');
      await prefs.remove('nv_refresh_token');
      await prefs.remove('nv_drive_file_id');
    } catch (_) {}

    // The items of the account disappear here. Their encrypted copy stays on this device.
    await VaultService().leaveAccount();

    notifyListeners();
  }

  // PKCE Code Verifier Generator (RFC 7636)
  String _generateCodeVerifier() {
    final random = Random.secure();
    final values = List<int>.generate(32, (i) => random.nextInt(256));
    return base64UrlEncode(values).replaceAll('=', '');
  }

  // PKCE Code Challenge Generator (SHA-256 base64url)
  String _generateCodeChallenge(String verifier) {
    final bytes = ascii.encode(verifier);
    final digest = sha256.convert(bytes);
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }

  String _successHtml(String name, String email) {
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>Google Sign-in Successful - NovaVault</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #f8fafd; display: flex; align-items: center; justify-content: center; min-height: 100vh; margin: 0; }
    .card { background: white; border-radius: 24px; padding: 40px; text-align: center; max-width: 420px; box-shadow: 0 4px 24px rgba(0,0,0,0.06); border: 1px solid #e0e2ec; }
    .check { width: 56px; height: 56px; background: #e6f4ea; color: #137333; border-radius: 50%; display: flex; align-items: center; justify-content: center; font-size: 28px; margin: 0 auto 16px; }
    h1 { font-size: 20px; color: #1f1f1f; margin-bottom: 6px; }
    p { font-size: 14px; color: #444746; line-height: 1.5; margin-bottom: 20px; }
    .email { background: #f1f3f4; padding: 8px 16px; border-radius: 20px; font-weight: 600; font-size: 13px; color: #1a73e8; display: inline-block; }
  </style>
</head>
<body>
  <div class="card">
    <div class="check">✓</div>
    <h1>Google Account Connected!</h1>
    <p>Welcome, <strong>$name</strong></p>
    <div class="email">$email</div>
    <p style="margin-top: 20px;">NovaVault is now syncing your encrypted vault via Google Drive AppData. You can safely close this browser window and return to NovaVault.</p>
  </div>
</body>
</html>
''';
  }

  String _errorHtml(String error) {
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <title>Sign-in Error - NovaVault</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #fdf2f2; display: flex; align-items: center; justify-content: center; min-height: 100vh; margin: 0; }
    .card { background: white; border-radius: 24px; padding: 40px; text-align: center; max-width: 420px; box-shadow: 0 4px 24px rgba(0,0,0,0.06); border: 1px solid #fecaca; }
    .cross { width: 56px; height: 56px; background: #fde8e8; color: #c5221f; border-radius: 50%; display: flex; align-items: center; justify-content: center; font-size: 28px; margin: 0 auto 16px; }
    h1 { font-size: 20px; color: #1f1f1f; margin-bottom: 6px; }
    p { font-size: 14px; color: #c5221f; line-height: 1.5; }
  </style>
</head>
<body>
  <div class="card">
    <div class="cross">✕</div>
    <h1>Authentication Failed</h1>
    <p>$error</p>
  </div>
</body>
</html>
''';
  }
}
