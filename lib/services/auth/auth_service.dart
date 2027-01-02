import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud/cloud_database.dart';
import 'auth_user.dart';

class AuthResult {
  const AuthResult({required this.success, this.message, this.user});

  final bool success;
  final String? message;
  final AuthUser? user;
}

/// Service managing user registration with unique User IDs, login authentication, and sessions.
class AuthService extends ChangeNotifier {
  AuthService._() {
    _ensureDefaultDemoUser();
  }

  static AuthService? _instance;
  static AuthService get instance => _instance ??= AuthService._();

  static const demoUserId = 'demo_user';
  static const demoPassword = 'SignTalk@123';

  static const _keyUsersList = 'st_registered_users_v1';
  static const _legacyKeyUserCredentials = 'st_user_credentials_v1';
  static const _keyActiveSessionUserId = 'st_active_session_user_id';
  static final _saltRandom = Random.secure();

  SharedPreferences? _prefs;
  AuthUser? _currentUser;
  bool _initialized = false;
  int _sessionEpoch = 0;

  final Map<String, AuthUser> _usersByUserId = {};
  // Kept strictly in memory (never written to disk/localStorage) for demo/VM test accounts.
  final Map<String, _MemorySecret> _localSecretsByUserId = {};

  bool get isInitialized => _initialized;
  bool get isAuthenticated => _currentUser != null;
  AuthUser? get currentUser => _currentUser;

  Future<void> load() async {
    _ensureDefaultDemoUser();
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs?.remove(_legacyKeyUserCredentials);
      _loadUsersFromStorage();
      _ensureDefaultDemoUser();
      _restoreSession();
      if (_currentUser?.userId == demoUserId || _currentUser?.userId == 'demo') {
        _currentUser = null;
        await _prefs?.remove(_keyActiveSessionUserId);
      }
      if (CloudDatabase.instance.ready) {
        final epoch = _sessionEpoch;
        final online = await CloudDatabase.instance.currentAccount();
        if (_sessionEpoch == epoch &&
            online != null &&
            online.userId != demoUserId &&
            (_currentUser == null || _currentUser!.userId == online.userId)) {
          _usersByUserId[online.userId] = online;
          _currentUser = online;
          await _prefs?.setString(_keyActiveSessionUserId, online.userId);
        }
      }
      await _persistUsers();
    } catch (e) {
      if (kDebugMode) debugPrint('[AuthService] Error loading auth state: $e');
    } finally {
      _initialized = true;
      notifyListeners();
    }
  }

  void _loadUsersFromStorage() {
    _usersByUserId.clear();
    _localSecretsByUserId.clear();
    final rawUsers = _prefs?.getString(_keyUsersList);
    if (rawUsers != null && rawUsers.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawUsers) as List<dynamic>;
        for (final item in decoded) {
          final user = AuthUser.fromMap(item as Map<String, dynamic>);
          _usersByUserId[user.userId.toLowerCase()] = user;
        }
      } catch (e) {
        if (kDebugMode) debugPrint('[AuthService] Error parsing stored users: $e');
      }
    }
  }

  void _ensureDefaultDemoUser() {
    _usersByUserId.putIfAbsent(
      demoUserId,
      () => AuthUser(
        id: 'usr_demo_001',
        userId: demoUserId,
        name: 'Demo User',
        email: 'demo@signtalk.org',
        role: 'ISL Signer & Advocate',
        createdAt: DateTime.now(),
      ),
    );
    _localSecretsByUserId[demoUserId] = _deriveSecret(demoPassword);

    _usersByUserId.putIfAbsent(
      'demo',
      () => AuthUser(
        id: 'usr_demo_002',
        userId: 'demo',
        name: 'Demo User',
        email: 'demo@signtalk.org',
        role: 'ISL Signer & Advocate',
        createdAt: DateTime.now(),
      ),
    );
    _localSecretsByUserId['demo'] = _deriveSecret('demo');
  }

  void _restoreSession() {
    final active = _prefs?.getString(_keyActiveSessionUserId)?.toLowerCase();
    _currentUser = active == null ? null : _usersByUserId[active];
  }

  static _MemorySecret _deriveSecret(String password, [Uint8List? existingSalt]) {
    final salt = existingSalt ??
        Uint8List.fromList(
          List<int>.generate(16, (_) => _saltRandom.nextInt(256)),
        );
    final hmac = Hmac(sha256, salt);
    var block = Uint8List.fromList(utf8.encode(password));
    for (var i = 0; i < 4096; i++) {
      block = Uint8List.fromList(hmac.convert([...block, ...salt]).bytes);
    }
    return _MemorySecret(salt: salt, digest: block);
  }

  static bool _verifySecret(_MemorySecret stored, String password) {
    final candidate = _deriveSecret(password, stored.salt);
    if (candidate.digest.length != stored.digest.length) return false;
    var diff = 0;
    for (var i = 0; i < stored.digest.length; i++) {
      diff |= candidate.digest[i] ^ stored.digest[i];
    }
    return diff == 0;
  }

  Future<void> _persistUsers() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs?.remove(_legacyKeyUserCredentials);
      final usersJson = jsonEncode(
        _usersByUserId.values.map((u) => u.toMap()).toList(),
      );
      await _prefs?.setString(_keyUsersList, usersJson);
    } catch (e) {
      if (kDebugMode) debugPrint('[AuthService] Error persisting users: $e');
    }
  }

  /// Checks whether a given User ID is available for registration (case-insensitive).
  bool isUserIdAvailable(String userId) {
    final cleaned = userId.trim().toLowerCase();
    if (cleaned.isEmpty) return false;
    return !_usersByUserId.containsKey(cleaned);
  }

  /// Registers a new user enforcing a strictly unique User ID.
  Future<AuthResult> register({
    required String userId,
    required String name,
    required String password,
    String? email,
    String? role,
  }) async {
    final cleanedUserId = userId.trim().toLowerCase();
    final trimmedName = name.trim();

    if (cleanedUserId.length < 3) {
      return const AuthResult(
        success: false,
        message: 'User ID must be at least 3 characters long.',
      );
    }

    // Disallow special characters that break URL/usernames
    final validIdRegex = RegExp(r'^[a-z0-9_.]+$');
    if (!validIdRegex.hasMatch(cleanedUserId)) {
      return const AuthResult(
        success: false,
        message: 'User ID can only contain letters, numbers, underscores (_), and dots (.).',
      );
    }

    if (!isUserIdAvailable(cleanedUserId)) {
      return AuthResult(
        success: false,
        message: 'User ID "@$cleanedUserId" is already taken. Please choose a unique User ID.',
      );
    }

    if (trimmedName.isEmpty) {
      return const AuthResult(
        success: false,
        message: 'Please enter your full name.',
      );
    }

    if (password.length < 6) {
      return const AuthResult(
        success: false,
        message: 'Password must be at least 6 characters long.',
      );
    }

    if (CloudDatabase.instance.ready) {
      if (cleanedUserId == demoUserId || cleanedUserId == 'demo') {
        return const AuthResult(
          success: false,
          message: 'That User ID is reserved for local demo mode.',
        );
      }
      final cloud = await CloudDatabase.instance.registerAccount(
        userId: cleanedUserId,
        password: password,
        name: trimmedName,
        email: (email ?? '').trim(),
        role: (role ?? 'ISL Communicator').trim(),
      );
      if (!cloud.success || cloud.user == null) {
        return AuthResult(
          success: false,
          message: cloud.message ?? 'Could not create account online.',
        );
      }
      return _startSession(cloud.user!);
    }
    if (kIsWeb) {
      return const AuthResult(
        success: false,
        message: 'Online registration requires an active Firebase connection.',
      );
    }

    final newUser = AuthUser(
      id: 'usr_${DateTime.now().millisecondsSinceEpoch}',
      userId: cleanedUserId,
      name: trimmedName,
      email: (email ?? '').trim(),
      role: (role ?? 'ISL Communicator').trim(),
      createdAt: DateTime.now(),
    );

    _usersByUserId[cleanedUserId] = newUser;
    _localSecretsByUserId[cleanedUserId] = _deriveSecret(password);
    await _persistUsers();

    // Auto log-in upon successful VM test registration
    return _startSession(newUser);
  }

  /// Opens the real Google account chooser. A profile is saved on first use.
  Future<AuthResult> signInWithGoogle({String role = 'Normal person'}) async {
    final cloud = await CloudDatabase.instance.signInWithGoogle(role: role);
    if (!cloud.success || cloud.user == null) {
      return AuthResult(success: false, message: cloud.message);
    }
    return _startSession(cloud.user!);
  }

  Future<AuthResult> sendPasswordReset(String identifier) async {
    final cloud = await CloudDatabase.instance.sendPasswordReset(identifier);
    return AuthResult(success: cloud.success, message: cloud.message);
  }

  Future<AuthResult> sendPhoneCode(String phone) async {
    final cloud = await CloudDatabase.instance.sendPhoneCode(phone);
    return AuthResult(success: cloud.success, message: cloud.message);
  }

  Future<AuthResult> confirmPhoneCode(String code) async {
    final cloud = await CloudDatabase.instance.confirmPhoneCode(code);
    if (!cloud.success) {
      return AuthResult(success: false, message: cloud.message);
    }
    if (cloud.user == null) {
      return AuthResult(success: true, message: cloud.message);
    }
    return _startSession(cloud.user!);
  }

  Future<AuthResult> finishPhoneAccount({
    required String userId,
    required String name,
    required String role,
  }) async {
    final cloud = await CloudDatabase.instance.saveSignedInProfile(
      userId: userId,
      name: name,
      role: role,
    );
    if (!cloud.success || cloud.user == null) {
      return AuthResult(success: false, message: cloud.message);
    }
    return _startSession(cloud.user!);
  }

  /// Authenticates an existing user via Firebase Auth (or explicit local demo mode).
  Future<AuthResult> login({
    required String userId,
    required String password,
  }) async {
    final cleanedUserId = userId.trim().toLowerCase();

    if (cleanedUserId.isEmpty) {
      return const AuthResult(
        success: false,
        message: 'Please enter your User ID.',
      );
    }

    final isDemoAccount = cleanedUserId == demoUserId || cleanedUserId == 'demo';
    if (!isDemoAccount) {
      if (CloudDatabase.instance.ready) {
        final cloud = await CloudDatabase.instance.loginAccount(
          userId: cleanedUserId,
          password: password,
        );
        if (cloud.success && cloud.user != null) {
          return _startSession(cloud.user!);
        }
        return AuthResult(
          success: false,
          message: cloud.message ?? 'Sign in failed.',
        );
      }
      if (kIsWeb) {
        return const AuthResult(
          success: false,
          message: 'Sign in requires an active Firebase connection.',
        );
      }
    }

    if (!_usersByUserId.containsKey(cleanedUserId)) {
      return AuthResult(
        success: false,
        message: 'No account found with User ID "@$cleanedUserId". Please register first.',
      );
    }

    final storedSecret = _localSecretsByUserId[cleanedUserId];
    if (storedSecret == null || !_verifySecret(storedSecret, password)) {
      return const AuthResult(
        success: false,
        message: 'Incorrect password. Please try again.',
      );
    }

    return _startSession(_usersByUserId[cleanedUserId]!);
  }

  Future<AuthResult> _startSession(AuthUser user) async {
    _sessionEpoch++;
    final cleanedUserId = user.userId.toLowerCase();
    _usersByUserId[cleanedUserId] = user;
    _currentUser = user;
    await _persistUsers();
    await _prefs?.setString(_keyActiveSessionUserId, cleanedUserId);
    notifyListeners();
    return AuthResult(
      success: true,
      message: 'Welcome, ${user.name}!',
      user: user,
    );
  }

  Future<AuthResult> updateName(String name) async {
    final user = _currentUser;
    if (user == null) {
      return const AuthResult(
        success: false,
        message: 'Sign in before changing your name.',
      );
    }
    final trimmed = name.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (trimmed.isEmpty) {
      return const AuthResult(
        success: false,
        message: 'Please enter your name.',
      );
    }
    if (trimmed.length > 40) {
      return const AuthResult(
        success: false,
        message: 'Use a shorter name.',
      );
    }
    final updated = user.copyWith(name: trimmed);
    _usersByUserId[user.userId.toLowerCase()] = updated;
    _currentUser = updated;
    await _persistUsers();
    notifyListeners();
    unawaited(
      CloudDatabase.instance.saveProfile(
        userId: updated.userId,
        name: updated.name,
        email: updated.email,
        role: updated.role,
      ),
    );
    return AuthResult(
      success: true,
      message: 'Name updated.',
      user: updated,
    );
  }

  Future<AuthResult> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final user = _currentUser;
    if (user == null) {
      return const AuthResult(
        success: false,
        message: 'Sign in before changing your password.',
      );
    }
    if (user.userId.toLowerCase() == demoUserId ||
        user.userId.toLowerCase() == 'demo') {
      return const AuthResult(
        success: false,
        message: 'The guest account keeps the password demo.',
      );
    }
    if (newPassword.length < 6) {
      return const AuthResult(
        success: false,
        message: 'Password must be at least 6 characters long.',
      );
    }
    if (newPassword == currentPassword) {
      return const AuthResult(
        success: false,
        message: 'Choose a different password.',
      );
    }
    if (CloudDatabase.instance.ready) {
      final cloudError = await CloudDatabase.instance.updatePasswordWithCurrent(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      if (cloudError != null) {
        return AuthResult(success: false, message: cloudError);
      }
      return const AuthResult(success: true, message: 'Password updated.');
    }
    if (kIsWeb) {
      return const AuthResult(
        success: false,
        message: 'Password changes require an active Firebase connection.',
      );
    }
    final stored = _localSecretsByUserId[user.userId.toLowerCase()];
    if (stored == null || !_verifySecret(stored, currentPassword)) {
      return const AuthResult(
        success: false,
        message: 'Current password is incorrect.',
      );
    }
    _localSecretsByUserId[user.userId.toLowerCase()] = _deriveSecret(newPassword);
    await _persistUsers();
    notifyListeners();
    return const AuthResult(success: true, message: 'Password updated.');
  }

  /// Ends the active user session and returns to login gate.
  Future<void> logout() async {
    final closingUserId = _currentUser?.userId;
    _sessionEpoch++;
    _currentUser = null;
    await _prefs?.remove(_keyActiveSessionUserId);
    notifyListeners();
    unawaited(CloudDatabase.instance.signOut(userId: closingUserId));
  }
}

class _MemorySecret {
  const _MemorySecret({required this.salt, required this.digest});

  final Uint8List salt;
  final Uint8List digest;
}
