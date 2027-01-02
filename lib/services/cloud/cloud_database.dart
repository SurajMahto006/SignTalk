import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../auth/auth_user.dart';
import 'firebase_config.dart';

class CloudSignIn {
  const CloudSignIn({
    required this.success,
    this.message,
    this.user,
    this.unavailable = false,
  });

  final bool success;
  final String? message;
  final AuthUser? user;

  /// The database could not be used. The phone copy can still sign the person in.
  final bool unavailable;
}

/// Accounts, contacts, and chats in Cloud Firestore.
///
/// The phone copy still works when Firebase keys are missing. The guest
/// account is never uploaded.
class CloudDatabase extends ChangeNotifier {
  CloudDatabase._();

  static final CloudDatabase instance = CloudDatabase._();

  bool ready = false;
  String? lastError;
  ConfirmationResult? _phoneConfirmation;

  String get statusLabel {
    if (ready) return 'Connected';
    return 'Not connected';
  }

  Future<void> start() async {
    if (!FirebaseConfig.isConfigured) {
      ready = false;
      notifyListeners();
      return;
    }
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(options: FirebaseConfig.options);
      }
      ready = true;
      lastError = null;
    } catch (error) {
      ready = false;
      lastError = error.toString();
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Firebase did not start: $error');
      }
    }
    notifyListeners();
  }

  bool _canSync(String userId) =>
      ready && userId.trim().toLowerCase() != FirebaseConfig.guestUserId;

  Future<String?> currentIdToken({bool forceRefresh = false}) async {
    if (!ready) return null;
    try {
      return await FirebaseAuth.instance.currentUser?.getIdToken(forceRefresh);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] ID token fetch failed: $error');
      }
      return null;
    }
  }

  String? get currentAuthUid {
    if (!ready) return null;
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  String get currentPhotoUrl {
    if (!ready) return '';
    try {
      return FirebaseAuth.instance.currentUser?.photoURL ?? '';
    } catch (_) {
      return '';
    }
  }

  static String pairIdFor(String a, String b) {
    final cleanA = a.trim().toLowerCase().replaceAll('@', '');
    final cleanB = b.trim().toLowerCase().replaceAll('@', '');
    final pair = [cleanA, cleanB]..sort();
    return '${pair[0]}__${pair[1]}';
  }

  DocumentReference<Map<String, dynamic>> _publicProfileDoc(String userId) {
    return FirebaseFirestore.instance
        .collection('public_profiles')
        .doc(userId.trim().toLowerCase());
  }

  DocumentReference<Map<String, dynamic>> _requestDoc(String pairId) {
    return FirebaseFirestore.instance
        .collection('contact_requests')
        .doc(pairId);
  }

  DocumentReference<Map<String, dynamic>> _conversationDoc(String pairId) {
    return FirebaseFirestore.instance
        .collection('conversations')
        .doc(pairId);
  }

  DocumentReference<Map<String, dynamic>> _userDoc(String userId) {
    return FirebaseFirestore.instance
        .collection('users')
        .doc(userId.trim().toLowerCase());
  }

  DocumentReference<Map<String, dynamic>> _handleDoc(String userId) {
    return FirebaseFirestore.instance
        .collection('handles')
        .doc(userId.trim().toLowerCase());
  }

  Future<CloudSignIn> registerAccount({
    required String userId,
    required String password,
    required String name,
    required String email,
    required String role,
  }) async {
    if (!_canSync(userId)) {
      return const CloudSignIn(
        success: false,
        message: 'Cloud sign-in is not available for this account.',
      );
    }
    final cleaned = userId.trim().toLowerCase();
    final inbox = email.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9_.]{3,32}$').hasMatch(cleaned)) {
      return const CloudSignIn(
        success: false,
        message:
            'User ID must be 3 to 32 characters (letters, numbers, underscores, and dots).',
      );
    }
    if (!inbox.contains('@') || !inbox.contains('.')) {
      return const CloudSignIn(
        success: false,
        message: 'Enter an email address you can open. Password reset is sent there.',
      );
    }
    final createdAt = DateTime.now().toIso8601String();
    try {
      final credential = await FirebaseAuth.instance
          .createUserWithEmailAndPassword(email: inbox, password: password);
      final uid = credential.user?.uid;
      if (uid == null) {
        return const CloudSignIn(
          success: false,
          message: 'The account was not created. Try again.',
        );
      }
      final profile = {
        'name': name,
        'email': inbox,
        'role': role,
        'authUid': uid,
        'createdAt': createdAt,
      };
      try {
        await _handleDoc(cleaned).set({'uid': uid, 'email': inbox});
        await _saveUserDoc(cleaned, profile);
        await syncPublicProfile(
          userId: cleaned,
          name: name,
          role: role,
          online: true,
        );
      } catch (error) {
        lastError = error.toString();
        if (kDebugMode) {
          debugPrint('[CloudDatabase] Profile save failed: $error');
        }
        try {
          await credential.user?.delete();
        } catch (_) {}
        notifyListeners();
        final taken = error.toString().contains('permission-denied');
        return CloudSignIn(
          success: false,
          message: taken
              ? 'User ID "@$cleaned" is already taken. Please choose another one.'
              : 'Could not save account profile online. Please try again.',
        );
      }
      notifyListeners();
      return CloudSignIn(success: true, user: _accountFromMap(cleaned, profile));
    } on FirebaseAuthException catch (error) {
      return _failedSignIn(error, userId: cleaned, emailAccount: true);
    } catch (error) {
      lastError = error.toString();
      notifyListeners();
      return const CloudSignIn(
        success: false,
        unavailable: true,
        message: 'Could not save this account online. It will stay on this phone.',
      );
    }
  }

  Future<CloudSignIn> loginAccount({
    required String userId,
    required String password,
  }) async {
    if (!_canSync(userId)) {
      return const CloudSignIn(
        success: false,
        message: 'Cloud sign-in is not available for this account.',
      );
    }
    final identifier = userId.trim();
    final cleaned = identifier.toLowerCase();
    try {
      final email = await _emailForSignIn(identifier);
      await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      final account = await currentAccount();
      lastError = null;
      notifyListeners();
      if (account != null) {
        return CloudSignIn(success: true, user: account);
      }
      return CloudSignIn(
        success: true,
        user: _accountFromMap(cleaned.contains('@') ? email.split('@').first : cleaned, {
          'name': cleaned.contains('@') ? email.split('@').first : cleaned,
          'email': email,
          'role': 'ISL Communicator',
        }),
      );
    } on FirebaseAuthException catch (error) {
      if (!cleaned.contains('@') &&
          (error.code == 'user-not-found' || error.code == 'invalid-credential')) {
        return const CloudSignIn(
          success: false,
          message:
              'Sign in with the email address you registered with (handle-only lookup is disabled to protect email privacy).',
        );
      }
      return _failedSignIn(error, userId: cleaned, emailAccount: cleaned.contains('@'));
    } catch (error) {
      lastError = error.toString();
      notifyListeners();
      return const CloudSignIn(
        success: false,
        unavailable: true,
        message: 'Could not reach the database. Check your connection and try again.',
      );
    }
  }

  Future<String> _emailForSignIn(String identifier) async {
    final trimmed = identifier.trim().toLowerCase();
    if (trimmed.contains('@')) return trimmed;
    return FirebaseConfig.emailForUserId(trimmed);
  }

  Future<AuthUser?> currentAccount() async {
    if (!ready) return null;
    final signedIn = FirebaseAuth.instance.currentUser;
    if (signedIn == null) return null;
    try {
      final byUid = await FirebaseFirestore.instance
          .collection('users')
          .where('authUid', isEqualTo: signedIn.uid)
          .limit(1)
          .get();
      if (byUid.docs.isNotEmpty) {
        final doc = byUid.docs.first;
        final userId = (doc.data()['userId'] as String?) ?? doc.id;
        if (userId == FirebaseConfig.guestUserId) return null;
        final account = _accountFromMap(userId, doc.data());
        unawaited(syncPublicProfile(
          userId: account.userId,
          name: account.name,
          role: account.role,
          online: true,
        ));
        return account;
      }
      final email = signedIn.email;
      if (email != null && email.endsWith('@signtalk.app')) {
        final userId = email.split('@').first;
        if (userId == FirebaseConfig.guestUserId) return null;
        final doc = await _userDoc(userId).get();
        final account = _accountFromMap(userId, doc.data());
        unawaited(syncPublicProfile(
          userId: account.userId,
          name: account.name,
          role: account.role,
          online: true,
        ));
        return account;
      }
      final phone = signedIn.phoneNumber;
      if (phone != null && phone.isNotEmpty) {
        final byPhone = await FirebaseFirestore.instance
            .collection('users')
            .where('phone', isEqualTo: phone)
            .limit(1)
            .get();
        if (byPhone.docs.isNotEmpty) {
          final doc = byPhone.docs.first;
          final userId = (doc.data()['userId'] as String?) ?? doc.id;
          final account = _accountFromMap(userId, doc.data());
          unawaited(syncPublicProfile(
            userId: account.userId,
            name: account.name,
            role: account.role,
            online: true,
          ));
          return account;
        }
      }
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Could not load the signed-in account: $error');
      }
      return null;
    }
  }

  Future<CloudSignIn> sendPasswordReset(String identifier) async {
    if (!await ensureReady()) {
      return const CloudSignIn(
        success: false,
        message: 'Password reset needs an internet connection.',
      );
    }
    final raw = identifier.trim();
    if (raw.isEmpty) {
      return const CloudSignIn(
        success: false,
        message: 'Enter the email or User ID for the account.',
      );
    }
    try {
      final email = await _emailForSignIn(raw);
      if (!email.contains('@') || email.endsWith('@signtalk.app')) {
        return const CloudSignIn(
          success: false,
          message:
              'That User ID has no inbox on the account. Use the email you registered with.',
        );
      }
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);
      return CloudSignIn(
        success: true,
        message: 'Reset link sent to $email. Open that inbox and follow the link.',
      );
    } on FirebaseAuthException catch (error) {
      if (error.code == 'user-not-found') {
        return const CloudSignIn(
          success: true,
          message:
              'If an account uses that email, a reset link is on its way. Check the inbox and the spam folder.',
        );
      }
      return _failedSignIn(error, userId: raw, emailAccount: true);
    } catch (error) {
      lastError = error.toString();
      notifyListeners();
      return const CloudSignIn(
        success: false,
        message: 'Could not send the reset email. Try again.',
      );
    }
  }

  static String normalizePhone(String raw) {
    final compact = raw.trim().replaceAll(RegExp(r'[\s\-()]'), '');
    if (compact.startsWith('+')) return compact;
    if (RegExp(r'^\d{10}$').hasMatch(compact)) return '+91$compact';
    return compact;
  }

  Future<CloudSignIn> sendPhoneCode(String phone) async {
    if (!await ensureReady()) {
      return const CloudSignIn(
        success: false,
        message: 'Phone sign-in needs an internet connection.',
      );
    }
    final number = normalizePhone(phone);
    if (!number.startsWith('+') || number.length < 8) {
      return const CloudSignIn(
        success: false,
        message: 'Use a full number with country code, such as +919876543210.',
      );
    }
    try {
      _phoneConfirmation = null;
      _phoneConfirmation = await FirebaseAuth.instance.signInWithPhoneNumber(
        number,
      );
      return CloudSignIn(success: true, message: 'Code sent to $number.');
    } on FirebaseAuthException catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Phone OTP error (${error.code}): ${error.message}');
      }
      return _failedSignIn(error, userId: number, emailAccount: false);
    } catch (error) {
      lastError = error.toString();
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Phone OTP send failed: $error');
      }
      notifyListeners();
      return const CloudSignIn(
        success: false,
        message:
            'Could not send the SMS code. Check reCAPTCHA, network access, and Firebase Phone Auth setup.',
      );
    }
  }

  Future<CloudSignIn> confirmPhoneCode(String code) async {
    final confirmation = _phoneConfirmation;
    if (confirmation == null) {
      return const CloudSignIn(
        success: false,
        message: 'Send a code to your phone first.',
      );
    }
    final digits = code.trim();
    if (digits.length < 6) {
      return const CloudSignIn(
        success: false,
        message: 'Enter the 6-digit code from the text message.',
      );
    }
    try {
      await confirmation.confirm(digits);
      _phoneConfirmation = null;
      final account = await currentAccount();
      if (account != null) {
        return CloudSignIn(success: true, user: account);
      }
      return const CloudSignIn(
        success: true,
        message: 'Code accepted. Choose a name and User ID to finish.',
      );
    } on FirebaseAuthException catch (error) {
      return _failedSignIn(error, userId: digits, emailAccount: false);
    } catch (error) {
      lastError = error.toString();
      notifyListeners();
      return const CloudSignIn(
        success: false,
        message: 'That code could not be checked. Send a new one.',
      );
    }
  }

  Future<CloudSignIn> saveSignedInProfile({
    required String userId,
    required String name,
    required String role,
    String? email,
    String? phone,
  }) async {
    if (!ready) {
      return const CloudSignIn(
        success: false,
        message: 'Cloud sign-in is not available right now.',
      );
    }
    final signedIn = FirebaseAuth.instance.currentUser;
    if (signedIn == null) {
      return const CloudSignIn(
        success: false,
        message: 'Verify your phone or email before saving the profile.',
      );
    }
    final cleaned = userId.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9_.]{3,32}$').hasMatch(cleaned)) {
      return const CloudSignIn(
        success: false,
        message:
            'User ID must be 3 to 32 characters (letters, numbers, underscores (_), and dots (.)).',
      );
    }
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      return const CloudSignIn(
        success: false,
        message: 'Please enter your full name.',
      );
    }
    try {
      var handleAvailable = true;
      try {
        final taken = await _handleDoc(cleaned).get();
        final owner = taken.data()?['uid'] as String?;
        if (taken.exists && owner != signedIn.uid) {
          handleAvailable = false;
        }
      } on FirebaseException catch (error) {
        if (error.code == 'permission-denied') {
          handleAvailable = false;
        } else {
          rethrow;
        }
      }
      if (!handleAvailable) {
        return CloudSignIn(
          success: false,
          message:
              'User ID "@$cleaned" is already taken. Please choose another one.',
        );
      }
      final inbox = (email ?? signedIn.email ?? '').trim().toLowerCase();
      final number = phone ?? signedIn.phoneNumber ?? '';
      final profile = {
        'name': trimmedName,
        'email': inbox,
        'phone': number,
        'role': role,
        'authUid': signedIn.uid,
        'createdAt': DateTime.now().toIso8601String(),
      };
      await _handleDoc(cleaned).set({
        'uid': signedIn.uid,
        'email': inbox,
      });
      await _saveUserDoc(cleaned, profile);
      await syncPublicProfile(
        userId: cleaned,
        name: trimmedName,
        role: role,
        photoUrl: signedIn.photoURL ?? '',
        online: true,
      );
      notifyListeners();
      return CloudSignIn(success: true, user: _accountFromMap(cleaned, profile));
    } on FirebaseException catch (error) {
      lastError = error.toString();
      notifyListeners();
      if (error.code == 'permission-denied') {
        return CloudSignIn(
          success: false,
          message:
              'User ID "@$cleaned" is already taken. Please choose another one.',
        );
      }
      return const CloudSignIn(
        success: false,
        message: 'Could not save this profile. Try again.',
      );
    } catch (error) {
      lastError = error.toString();
      notifyListeners();
      return const CloudSignIn(
        success: false,
        message: 'Could not save this profile. Try again.',
      );
    }
  }

  Future<CloudSignIn> signInWithGoogle({String role = 'Normal person'}) async {
    if (!await ensureReady()) {
      return const CloudSignIn(
        success: false,
        message: 'Google sign-in could not reach Firebase. Check your internet connection and try again.',
      );
    }
    try {
      final credential = await FirebaseAuth.instance.signInWithPopup(
        GoogleAuthProvider(),
      );
      final existing = await currentAccount();
      if (existing != null) {
        return CloudSignIn(success: true, user: existing);
      }
      final googleUser = credential.user;
      final email = (googleUser?.email ?? '').trim().toLowerCase();
      if (!email.contains('@')) {
        return const CloudSignIn(
          success: false,
          message: 'Google did not share an email for this account.',
        );
      }
      var baseHandle = email
          .split('@')
          .first
          .replaceAll(RegExp(r'[^a-z0-9_.]'), '');
      if (baseHandle.length < 3) baseHandle = 'user$baseHandle';
      if (baseHandle.length > 26) baseHandle = baseHandle.substring(0, 26);
      var handle = baseHandle;
      final uid = googleUser?.uid;
      for (var suffix = 0; suffix < 50; suffix += 1) {
        handle = suffix == 0 ? baseHandle : '$baseHandle$suffix';
        try {
          final existingHandle = await _handleDoc(handle).get();
          final owner = existingHandle.data()?['uid'] as String?;
          if (!existingHandle.exists || owner == uid) {
            break;
          }
        } on FirebaseException catch (error) {
          // /handles/{handle} denies reads when owned by another UID.
          if (error.code == 'permission-denied') {
            continue;
          }
          rethrow;
        }
      }
      final name = (googleUser?.displayName ?? handle).trim();
      return await saveSignedInProfile(
        userId: handle,
        name: name.isEmpty ? handle : name,
        role: role,
        email: email,
      );
    } on FirebaseAuthException catch (error) {
      return _failedSignIn(error, userId: 'google', emailAccount: true);
    } catch (error) {
      lastError = error.toString();
      notifyListeners();
      return const CloudSignIn(
        success: false,
        message: 'Google sign-in did not finish. Try again.',
      );
    }
  }

  Future<String?> updatePasswordWithCurrent({
    required String currentPassword,
    required String newPassword,
  }) async {
    if (!ready) return 'Cloud sign-in is not available.';
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.email == null) {
      return 'Re-sign in before changing your password.';
    }
    try {
      final cred = EmailAuthProvider.credential(
        email: user.email!,
        password: currentPassword,
      );
      await user.reauthenticateWithCredential(cred);
      await user.updatePassword(newPassword);
      return null;
    } on FirebaseAuthException catch (error) {
      return error.message ?? 'Could not update the password.';
    } catch (_) {
      return 'Could not update the password.';
    }
  }

  Future<void> _saveUserDoc(String userId, Map<String, dynamic> profile) async {
    await _userDoc(userId).set({
      'userId': userId,
      ...profile,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  CloudSignIn _failedSignIn(
    FirebaseAuthException error, {
    required String userId,
    required bool emailAccount,
  }) {
    final unavailable = _cloudUnavailable(error.code);
    if (unavailable) {
      ready = false;
      lastError = error.code;
      notifyListeners();
    }
    return CloudSignIn(
      success: false,
      unavailable: unavailable,
      message: _friendlyAuthMessage(
        error,
        userId: userId,
        emailAccount: emailAccount,
      ),
    );
  }

  Future<bool> ensureReady() async {
    if (ready) return true;
    await start();
    return ready;
  }

  bool _cloudUnavailable(String code) {
    return code.contains('api-key') || code == 'app-not-authorized';
  }

  String _operationNotAllowed(FirebaseAuthException error) {
    final detail = (error.message ?? '').toLowerCase();
    if (detail.contains('region')) {
      return 'SMS delivery is blocked for this country in Firebase Authentication -> Settings -> SMS region policy.';
    }
    if (detail.contains('billing') || detail.contains('blaze')) {
      return 'Firebase Phone SMS requires a linked Blaze billing plan in Firebase Console.';
    }
    if (detail.contains('google')) {
      return 'Google sign-in is disabled in Firebase Console -> Authentication -> Sign-in method.';
    }
    if (detail.contains('phone') || detail.contains('sms')) {
      return 'Phone OTP sign-in is disabled in Firebase Console -> Authentication -> Sign-in method.';
    }
    return 'This sign-in method is turned off in Firebase Authentication.';
  }

  String _friendlyAuthMessage(
    FirebaseAuthException error, {
    required String userId,
    required bool emailAccount,
  }) {
    final code = error.code;
    if (code.contains('api-key') || code == 'app-not-authorized') {
      return 'Firebase configuration could not authorize this app ($code). Check your Firebase keys.';
    }
    return switch (code) {
      'email-already-in-use' =>
        emailAccount
            ? 'An account already uses this email. Sign in, or tap Forgot password.'
            : 'User ID "@$userId" is already taken. Please choose another one.',
      'invalid-email' => 'Enter a valid email address.',
      'invalid-credential' || 'user-not-found' || 'wrong-password' =>
        emailAccount
            ? 'That email and password do not match. Try again, or tap Forgot password.'
            : 'That User ID and password do not match. Try again, or create an account.',
      'user-disabled' => 'This account has been disabled.',
      'invalid-phone-number' || 'missing-phone-number' =>
        'That phone number is not valid. Include the country code, such as +91.',
      'invalid-verification-code' || 'invalid-verification-id' =>
        'That verification code is incorrect. Check the SMS and try again.',
      'session-expired' || 'code-expired' =>
        'That verification code expired. Tap Resend OTP for a new code.',
      'captcha-check-failed' ||
      'invalid-app-credential' ||
      'missing-app-credential' ||
      'app-verification-failed' ||
      'recaptcha-not-enabled' ||
      'missing-recaptcha-token' =>
        'reCAPTCHA verification failed ($code). Allow Google reCAPTCHA cookies and check Firebase Authorized Domains / Phone Auth billing.',
      'quota-exceeded' => 'SMS quota exceeded for now. Please try again later.',
      'operation-not-allowed' => _operationNotAllowed(error),
      'unauthorized-domain' =>
        'This domain is not in Firebase Authorized Domains yet. Add this hostname in Firebase Console -> Authentication -> Settings -> Authorized domains.',
      'network-request-failed' =>
        'Network error reaching Firebase. Check your internet connection and try again.',
      'too-many-requests' =>
        'Too many attempts. Wait a minute and try again.',
      'weak-password' => 'Use a password of at least 6 characters.',
      'popup-blocked' =>
        'Google sign-in popup was blocked by the browser. Allow popups for this site and try again.',
      'popup-closed-by-user' || 'cancelled-popup-request' =>
        'Google sign-in was closed before finishing.',
      'account-exists-with-different-credential' =>
        'An account already exists with this email using a different sign-in method.',
      'requires-recent-login' => 'Please sign in again before completing this change.',
      _ => 'Authentication failed ($code). Try again.',
    };
  }

  AuthUser _accountFromMap(String userId, Map<String, dynamic>? data) {
    return AuthUser(
      id: 'usr_$userId',
      userId: userId,
      name: data?['name'] as String? ?? userId,
      email: data?['email'] as String? ?? '',
      role: data?['role'] as String? ?? 'ISL Communicator',
      createdAt:
          DateTime.tryParse(data?['createdAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }

  CollectionReference<Map<String, dynamic>> _contacts(String userId) {
    return FirebaseFirestore.instance
        .collection('users')
        .doc(userId.trim().toLowerCase())
        .collection('contacts');
  }

  Future<void> signInAccount({
    required String userId,
    required String password,
    required String name,
    required String email,
    required String role,
  }) async {
    if (!_canSync(userId)) return;
    final accountEmail = FirebaseConfig.emailForUserId(userId);
    try {
      try {
        await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: accountEmail,
          password: password,
        );
      } on FirebaseAuthException catch (error) {
        final missing =
            error.code == 'user-not-found' || error.code == 'invalid-credential';
        if (!missing) rethrow;
        await FirebaseAuth.instance.createUserWithEmailAndPassword(
          email: accountEmail,
          password: password,
        );
      }
      await FirebaseFirestore.instance
          .collection('users')
          .doc(userId.trim().toLowerCase())
          .set({
            'userId': userId.trim().toLowerCase(),
            'name': name,
            'email': email,
            'role': role,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
      lastError = null;
    } catch (error) {
      lastError = error.toString();
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Account sync failed: $error');
      }
    }
    notifyListeners();
  }

  Future<void> saveProfile({
    required String userId,
    required String name,
    required String email,
    required String role,
  }) async {
    if (!_canSync(userId)) return;
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(userId.trim().toLowerCase())
          .set({
            'userId': userId.trim().toLowerCase(),
            'name': name,
            'email': email,
            'role': role,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
      await syncPublicProfile(
        userId: userId,
        name: name,
        role: role,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Profile save failed: $error');
      }
    }
  }

  Future<void> signOut({String? userId}) async {
    if (!ready) return;
    if (userId != null && userId.trim().isNotEmpty) {
      await updatePresence(userId: userId, online: false);
    }
    try {
      await FirebaseAuth.instance.signOut();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Sign out failed: $error');
      }
    }
  }

  Future<void> syncPublicProfile({
    required String userId,
    required String name,
    required String role,
    String? photoUrl,
    bool online = true,
    bool? searchable,
    bool? allowRequests,
    bool? shareOnline,
    bool? shareLastSeen,
  }) async {
    final cleaned = userId.trim().toLowerCase();
    if (!_canSync(cleaned) || !RegExp(r'^[a-z0-9_.]{3,32}$').hasMatch(cleaned)) {
      return;
    }
    final uid = currentAuthUid;
    if (uid == null || uid.isEmpty) return;
    final effectiveOnline = shareOnline == false ? false : online;
    try {
      await _publicProfileDoc(cleaned).set({
        'username': cleaned,
        'name': name.trim().isEmpty ? cleaned : name.trim(),
        'role': role.trim().isEmpty ? 'Normal person' : role.trim(),
        'photoUrl': (photoUrl ?? currentPhotoUrl).trim(),
        'authUid': uid,
        'online': effectiveOnline,
        'searchable': ?searchable,
        'allowRequests': ?allowRequests,
        'shareOnline': ?shareOnline,
        'shareLastSeen': ?shareLastSeen,
        'lastSeen': FieldValue.serverTimestamp(),
        'heartbeatAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Public profile sync failed: $error');
      }
    }
  }

  Future<void> updatePresence({
    required String userId,
    required bool online,
  }) async {
    final cleaned = userId.trim().toLowerCase();
    if (!_canSync(cleaned) || !RegExp(r'^[a-z0-9_.]{3,32}$').hasMatch(cleaned)) {
      return;
    }
    final uid = currentAuthUid;
    if (uid == null || uid.isEmpty) return;
    try {
      await _publicProfileDoc(cleaned).set({
        'username': cleaned,
        'authUid': uid,
        'online': online,
        'lastSeen': FieldValue.serverTimestamp(),
        if (online) 'heartbeatAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Presence update failed: $error');
      }
    }
  }

  Future<Map<String, dynamic>?> fetchPublicProfile(String username) async {
    if (!ready) return null;
    final clean = username.trim().toLowerCase().replaceAll('@', '');
    if (clean.isEmpty) return null;
    try {
      final doc = await _publicProfileDoc(clean).get();
      if (!doc.exists) return null;
      return {...?doc.data(), 'username': doc.id};
    } catch (_) {
      return null;
    }
  }

  Stream<Map<String, dynamic>?> watchPublicProfile(String username) {
    if (!ready) return const Stream.empty();
    final clean = username.trim().toLowerCase().replaceAll('@', '');
    if (clean.isEmpty) return const Stream.empty();
    return _publicProfileDoc(clean).snapshots().map(
      (doc) => doc.exists ? {...?doc.data(), 'username': doc.id} : null,
    );
  }

  Future<List<Map<String, dynamic>>> searchPublicProfiles(
    String query, {
    String? excludeUserId,
  }) async {
    if (!ready) return const [];
    final clean = query.trim().toLowerCase().replaceAll('@', '');
    if (clean.isEmpty) return const [];
    final exclude = (excludeUserId ?? '').trim().toLowerCase();
    final results = <String, Map<String, dynamic>>{};
    try {
      final exact = await _publicProfileDoc(clean).get();
      if (exact.exists && exact.data() != null) {
        results[exact.id] = {...exact.data()!, 'username': exact.id};
      }
      final prefixSnap = await FirebaseFirestore.instance
          .collection('public_profiles')
          .where('username', isGreaterThanOrEqualTo: clean)
          .where('username', isLessThan: '$clean\uf8ff')
          .limit(20)
          .get();
      for (final doc in prefixSnap.docs) {
        results[doc.id] = {...doc.data(), 'username': doc.id};
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Search public profiles failed: $error');
      }
    }
    if (exclude.isNotEmpty) {
      results.remove(exclude);
    }
    return results.values
        .where((row) => row['searchable'] != false)
        .toList();
  }

  Stream<List<Map<String, dynamic>>> watchIncomingRequests(String authUid) {
    if (!ready || authUid.isEmpty) return const Stream.empty();
    return FirebaseFirestore.instance
        .collection('contact_requests')
        .where('toAuthUid', isEqualTo: authUid)
        .snapshots()
        .map((snap) => [
              for (final doc in snap.docs) {...doc.data(), 'id': doc.id},
            ]);
  }

  Stream<List<Map<String, dynamic>>> watchOutgoingRequests(String authUid) {
    if (!ready || authUid.isEmpty) return const Stream.empty();
    return FirebaseFirestore.instance
        .collection('contact_requests')
        .where('fromAuthUid', isEqualTo: authUid)
        .snapshots()
        .map((snap) => [
              for (final doc in snap.docs) {...doc.data(), 'id': doc.id},
            ]);
  }

  Future<String?> sendContactRequest({
    required AuthUser fromUser,
    required String toUsername,
  }) async {
    if (!ready) return 'Connect online to send contact requests.';
    final fromUid = currentAuthUid;
    if (fromUid == null || fromUid.isEmpty) {
      return 'Sign in online before sending requests.';
    }
    final fromHandle = fromUser.userId.trim().toLowerCase();
    final targetHandle = toUsername.trim().toLowerCase().replaceAll('@', '');
    if (targetHandle.isEmpty) return 'Enter a valid username.';
    if (fromHandle == targetHandle) {
      return 'You cannot send a connection request to yourself.';
    }

    try {
      final targetProfile = await fetchPublicProfile(targetHandle);
      if (targetProfile == null) {
        return 'No registered SignTalk user found for "@$targetHandle".';
      }
      final toUid = (targetProfile['authUid'] as String? ?? '').trim();
      if (toUid.isEmpty || toUid == fromUid) {
        return 'Cannot send request to this account.';
      }
      if (targetProfile['allowRequests'] == false) {
        return '@$targetHandle is not accepting new connection requests right now.';
      }
      final pairId = pairIdFor(fromHandle, targetHandle);
      final reqRef = _requestDoc(pairId);
      final existing = await reqRef.get();
      if (existing.exists) {
        final data = existing.data() ?? const <String, dynamic>{};
        final status = (data['status'] as String? ?? '').toLowerCase();
        if (status == 'accepted') {
          return 'You are already connected with @$targetHandle.';
        }
        if (status == 'pending') {
          return 'A connection request with @$targetHandle is already pending.';
        }
        // Declined previously: remove old doc so sender can create a fresh request.
        await reqRef.delete();
      }

      await reqRef.set({
        'pairId': pairId,
        'fromUserId': fromHandle,
        'fromAuthUid': fromUid,
        'fromName': fromUser.name.trim().isEmpty ? fromHandle : fromUser.name.trim(),
        'fromRole': fromUser.role.trim().isEmpty ? 'Normal person' : fromUser.role.trim(),
        'fromPhotoUrl': currentPhotoUrl,
        'toUserId': targetHandle,
        'toAuthUid': toUid,
        'toName': (targetProfile['name'] as String? ?? targetHandle).trim(),
        'toRole': (targetProfile['role'] as String? ?? 'SignTalk Member').trim(),
        'toPhotoUrl': (targetProfile['photoUrl'] as String? ?? '').trim(),
        'status': 'pending',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Send request failed: $error');
      }
      return 'Could not send connection request. Try again.';
    }
  }

  Future<String?> acceptContactRequest(String pairId) async {
    if (!ready) return 'Offline';
    final uid = currentAuthUid;
    if (uid == null || uid.isEmpty) return 'Sign in required.';
    try {
      final ref = _requestDoc(pairId);
      final snap = await ref.get();
      if (!snap.exists) return 'Request no longer exists.';
      final data = snap.data() ?? const <String, dynamic>{};
      if (data['toAuthUid'] != uid) {
        return 'Only the recipient can accept this request.';
      }
      final fromUser = (data['fromUserId'] as String? ?? '').trim();
      final toUser = (data['toUserId'] as String? ?? '').trim();
      final fromUid = (data['fromAuthUid'] as String? ?? '').trim();
      final toUid = (data['toAuthUid'] as String? ?? '').trim();

      await ref.update({
        'status': 'accepted',
        'updatedAt': FieldValue.serverTimestamp(),
      });
      if (fromUser.isNotEmpty && toUser.isNotEmpty && fromUid.isNotEmpty && toUid.isNotEmpty) {
        final participants = [fromUser, toUser]..sort();
        final participantUids = [fromUid, toUid];
        await _conversationDoc(pairId).set({
          'pairId': pairId,
          'participants': participants,
          'participantUids': participantUids,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Accept request failed: $error');
      }
      return 'Could not accept request.';
    }
  }

  Future<void> declineContactRequest(String pairId) async {
    if (!ready) return;
    try {
      await _requestDoc(pairId).update({
        'status': 'declined',
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Decline request failed: $error');
      }
    }
  }

  Future<void> cancelContactRequest(String pairId) async {
    if (!ready) return;
    try {
      await _requestDoc(pairId).delete();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Cancel request failed: $error');
      }
    }
  }

  Stream<List<Map<String, dynamic>>> watchCloudCalls(String authUid) {
    if (!ready || authUid.isEmpty) return const Stream.empty();
    return FirebaseFirestore.instance
        .collection('calls')
        .where('participantUids', arrayContains: authUid)
        .limit(50)
        .snapshots()
        .map((snap) => [
              for (final doc in snap.docs) {...doc.data(), 'callId': doc.id},
            ]);
  }

  Future<void> createInitialCallRecord({
    required String callId,
    required String callerUserId,
    required String callerName,
    required String recipientUserId,
    required String recipientName,
    required String mediaType,
    required DateTime initiatedAt,
  }) async {
    if (!ready || callId.trim().isEmpty) return;
    final cleanCaller = callerUserId.trim().toLowerCase().replaceAll('@', '');
    final cleanRecipient = recipientUserId.trim().toLowerCase().replaceAll('@', '');
    final myUid = currentAuthUid;
    if (myUid == null || myUid.isEmpty || cleanCaller.isEmpty || cleanRecipient.isEmpty) {
      return;
    }
    try {
      final prof = await fetchPublicProfile(cleanRecipient);
      final rUid = (prof?['authUid'] as String? ?? '').trim();
      if (rUid.isEmpty || rUid == myUid) return;
      final pairId = pairIdFor(cleanCaller, cleanRecipient);
      await FirebaseFirestore.instance.collection('calls').doc(callId).set({
        'callId': callId,
        'pairId': pairId,
        'callerUid': myUid,
        'callerUserId': cleanCaller,
        'callerName': callerName.trim().isEmpty ? cleanCaller : callerName.trim(),
        'recipientUid': rUid,
        'recipientUserId': cleanRecipient,
        'recipientName': recipientName.trim().isEmpty ? cleanRecipient : recipientName.trim(),
        'participantUids': [myUid, rUid],
        'participantUserIds': [cleanCaller, cleanRecipient],
        'mediaType': mediaType,
        'outcome': 'calling',
        'initiatedAt': Timestamp.fromDate(initiatedAt),
        'clientInitiatedAt': initiatedAt.toIso8601String(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Initial call save failed: $error');
      }
    }
  }

  Future<void> saveCanonicalCallRecord({
    required String callId,
    required String callerUserId,
    required String callerName,
    required String recipientUserId,
    required String recipientName,
    required String mediaType,
    required String outcome,
    required String initiatorUserId,
    required int connectedDurationSec,
    required DateTime initiatedAt,
    DateTime? ringingAckAt,
    DateTime? answeredAt,
    required DateTime endedAt,
    String? callerUid,
    String? recipientUid,
  }) async {
    if (!ready || callId.trim().isEmpty) return;
    final cleanCaller = callerUserId.trim().toLowerCase().replaceAll('@', '');
    final cleanRecipient = recipientUserId.trim().toLowerCase().replaceAll('@', '');
    if (cleanCaller.isEmpty || cleanRecipient.isEmpty) return;

    try {
      String cUid = (callerUid ?? '').trim();
      String rUid = (recipientUid ?? '').trim();
      if (cUid.isEmpty) {
        final prof = await fetchPublicProfile(cleanCaller);
        cUid = (prof?['authUid'] as String? ?? '').trim();
      }
      if (rUid.isEmpty) {
        final prof = await fetchPublicProfile(cleanRecipient);
        rUid = (prof?['authUid'] as String? ?? '').trim();
      }
      final myUid = currentAuthUid;
      if (myUid == null || myUid.isEmpty || cUid.isEmpty || rUid.isEmpty) return;
      final participantUids = <String>{cUid, rUid}.toList();
      if (participantUids.length != 2) return;

      final pairId = pairIdFor(cleanCaller, cleanRecipient);
      final cleanInitiator = initiatorUserId.trim().toLowerCase();
      final endedByUid = cleanInitiator == cleanCaller
          ? cUid
          : (cleanInitiator == cleanRecipient ? rUid : myUid);

      final callRef = FirebaseFirestore.instance.collection('calls').doc(callId);
      final canCreateCallDoc = myUid == cUid;
      final existingCallSnap = canCreateCallDoc ? null : await callRef.get();
      if (canCreateCallDoc || (existingCallSnap?.exists ?? false)) {
        final payload = <String, dynamic>{
          'outcome': outcome,
          if (ringingAckAt != null) 'ringingAt': Timestamp.fromDate(ringingAckAt),
          if (answeredAt != null) 'connectedAt': Timestamp.fromDate(answeredAt),
          'endedAt': Timestamp.fromDate(endedAt),
          'durationSeconds': connectedDurationSec.clamp(0, 86400),
          'endedByUid': endedByUid,
          'endReason': outcome,
          'updatedAt': FieldValue.serverTimestamp(),
        };
        if (existingCallSnap?.exists == true) {
          await callRef.update(payload);
        } else {
          await callRef.set({
            'callId': callId,
            'pairId': pairId,
            'callerUid': cUid,
            'callerUserId': cleanCaller,
            'callerName': callerName.trim().isEmpty ? cleanCaller : callerName.trim(),
            'recipientUid': rUid,
            'recipientUserId': cleanRecipient,
            'recipientName': recipientName.trim().isEmpty ? cleanRecipient : recipientName.trim(),
            'participantUids': participantUids,
            'participantUserIds': [cleanCaller, cleanRecipient],
            'mediaType': mediaType,
            'initiatedAt': Timestamp.fromDate(initiatedAt),
            'clientInitiatedAt': initiatedAt.toIso8601String(),
            ...payload,
          }, SetOptions(merge: true));
        }
      }

      final summaryBody = _callTimelineSummary(mediaType, outcome, connectedDurationSec);
      final callMetaPayload = {
        'callId': callId,
        'callerUid': cUid,
        'callerUserId': cleanCaller,
        'recipientUid': rUid,
        'recipientUserId': cleanRecipient,
        'mediaType': mediaType,
        'outcome': outcome,
        'ended': true,
        'durationSeconds': connectedDurationSec.clamp(0, 86400),
      };
      final msgRef = _conversationDoc(pairId).collection('messages').doc(callId);
      final existingMsg = await msgRef.get();
      if (existingMsg.exists) {
        await msgRef.update({
          'body': summaryBody,
          'callMeta': callMetaPayload,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        final senderHandle = myUid == cUid ? cleanCaller : cleanRecipient;
        await msgRef.set({
          'senderUserId': senderHandle,
          'senderAuthUid': myUid,
          'kind': 'call',
          'body': summaryBody,
          'callMeta': callMetaPayload,
          'deletedForEveryone': false,
          'reactions': <String, dynamic>{},
          'deletedFor': <String, dynamic>{},
          'starredBy': <String, dynamic>{},
          'clientCreatedAt': initiatedAt.toIso8601String(),
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Canonical call save failed: $error');
      }
    }
  }

  static String _callTimelineSummary(String mediaType, String outcome, int sec) {
    final kind = mediaType == 'audio' ? 'Audio call' : 'Video call';
    if (outcome == 'completed' && sec > 0) {
      final m = (sec ~/ 60).toString().padLeft(2, '0');
      final s = (sec % 60).toString().padLeft(2, '0');
      return '$kind • $m:$s';
    }
    return switch (outcome) {
      'missed' => 'Missed ${kind.toLowerCase()}',
      'declined' => '$kind declined',
      'cancelled' => '$kind cancelled',
      'unavailable' => '$kind unavailable',
      'busy' => '$kind busy',
      'failed' => '$kind connection failed',
      _ => '$kind ended',
    };
  }

  Stream<List<Map<String, dynamic>>> watchSharedMessages({
    required String userA,
    required String userB,
  }) {
    if (!ready) return const Stream.empty();
    final pairId = pairIdFor(userA, userB);
    return _conversationDoc(pairId)
        .collection('messages')
        .orderBy('clientCreatedAt')
        .snapshots()
        .map((snap) => [
              for (final doc in snap.docs) {...doc.data(), 'cloudId': doc.id},
            ]);
  }

  Future<String?> sendSharedMessage({
    required String senderUserId,
    required String recipientUserId,
    required String recipientAuthUid,
    required String kind,
    required String body,
    required DateTime createdAt,
    String? clientMessageId,
    Map<String, dynamic>? replyTo,
    bool forwarded = false,
  }) async {
    final senderHandle = senderUserId.trim().toLowerCase();
    final recipientHandle = recipientUserId.trim().toLowerCase().replaceAll('@', '');
    if (!_canSync(senderHandle) || recipientHandle.isEmpty) return null;
    final senderUid = currentAuthUid;
    if (senderUid == null || senderUid.isEmpty) return null;

    final pairId = pairIdFor(senderHandle, recipientHandle);
    try {
      final participants = [senderHandle, recipientHandle]..sort();
      final uids = <String>[
        senderUid,
        if (recipientAuthUid.isNotEmpty) recipientAuthUid,
      ];
      await _conversationDoc(pairId).set({
        'pairId': pairId,
        'participants': participants,
        'participantUids': uids,
        'lastMessage': body,
        'lastSender': senderHandle,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      final payload = <String, dynamic>{
        'senderUserId': senderHandle,
        'senderAuthUid': senderUid,
        'kind': kind,
        'body': body,
        'forwarded': forwarded,
        'deletedForEveryone': false,
        'reactions': <String, dynamic>{},
        'deletedFor': <String, dynamic>{},
        'starredBy': <String, dynamic>{},
        'replyTo': ?replyTo,
        'clientCreatedAt': createdAt.toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      };
      final collection = _conversationDoc(pairId).collection('messages');
      if (clientMessageId != null && clientMessageId.trim().isNotEmpty) {
        final cleanId = clientMessageId.trim();
        await collection.doc(cleanId).set(payload);
        return cleanId;
      }
      final msgRef = await collection.add(payload);
      return msgRef.id;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Shared message send failed: $error');
      }
      return null;
    }
  }

  Future<bool> editSharedMessage({
    required String userA,
    required String userB,
    required String messageId,
    required String newBody,
  }) async {
    if (!ready || messageId.trim().isEmpty) return false;
    final pairId = pairIdFor(userA, userB);
    try {
      await _conversationDoc(pairId)
          .collection('messages')
          .doc(messageId.trim())
          .update({
            'body': newBody,
            'editedAt': FieldValue.serverTimestamp(),
          });
      return true;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Edit message failed: $error');
      }
      return false;
    }
  }

  Future<bool> deleteSharedMessageForEveryone({
    required String userA,
    required String userB,
    required String messageId,
  }) async {
    if (!ready || messageId.trim().isEmpty) return false;
    final pairId = pairIdFor(userA, userB);
    try {
      await _conversationDoc(pairId)
          .collection('messages')
          .doc(messageId.trim())
          .update({
            'deletedForEveryone': true,
            'body': 'This message was deleted',
            'deletedAt': FieldValue.serverTimestamp(),
          });
      return true;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Delete for everyone failed: $error');
      }
      return false;
    }
  }

  Future<void> deleteSharedMessageForMe({
    required String userA,
    required String userB,
    required String messageId,
  }) async {
    final uid = currentAuthUid;
    if (!ready || uid == null || uid.isEmpty || messageId.trim().isEmpty) return;
    final pairId = pairIdFor(userA, userB);
    try {
      await _conversationDoc(pairId)
          .collection('messages')
          .doc(messageId.trim())
          .update({'deletedFor.$uid': true});
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Delete for me failed: $error');
      }
    }
  }

  Future<void> toggleSharedMessageReaction({
    required String userA,
    required String userB,
    required String messageId,
    required String? emoji,
  }) async {
    final uid = currentAuthUid;
    if (!ready || uid == null || uid.isEmpty || messageId.trim().isEmpty) return;
    final pairId = pairIdFor(userA, userB);
    try {
      await _conversationDoc(pairId)
          .collection('messages')
          .doc(messageId.trim())
          .update({
            'reactions.$uid': emoji ?? FieldValue.delete(),
          });
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Reaction update failed: $error');
      }
    }
  }

  Future<void> toggleSharedMessageStar({
    required String userA,
    required String userB,
    required String messageId,
    required bool starred,
  }) async {
    final uid = currentAuthUid;
    if (!ready || uid == null || uid.isEmpty || messageId.trim().isEmpty) return;
    final pairId = pairIdFor(userA, userB);
    try {
      await _conversationDoc(pairId)
          .collection('messages')
          .doc(messageId.trim())
          .update({
            'starredBy.$uid': starred ? true : FieldValue.delete(),
          });
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Star update failed: $error');
      }
    }
  }

  Future<void> clearSharedConversation({
    required String userA,
    required String userB,
  }) async {
    if (!ready) return;
    final pairId = pairIdFor(userA, userB);
    try {
      final msgs = await _conversationDoc(pairId).collection('messages').get();
      for (final m in msgs.docs) {
        await m.reference.delete();
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Clear shared conversation failed: $error');
      }
    }
  }

  Future<void> saveContact({
    required String userId,
    required String name,
  }) async {
    if (!_canSync(userId)) return;
    try {
      await _contacts(userId).doc(FirebaseConfig.documentId(name)).set({
        'name': name,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Contact save failed: $error');
      }
    }
  }

  Future<void> renameContact({
    required String userId,
    required String fromName,
    required String toName,
  }) async {
    if (!_canSync(userId)) return;
    try {
      final from = _contacts(userId).doc(FirebaseConfig.documentId(fromName));
      final to = _contacts(userId).doc(FirebaseConfig.documentId(toName));
      final messages = await from.collection('messages').get();
      for (final message in messages.docs) {
        await to.collection('messages').doc(message.id).set(message.data());
        await message.reference.delete();
      }
      await to.set({
        'name': toName,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await from.delete();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Contact rename failed: $error');
      }
    }
  }

  Future<void> clearMessages({
    required String userId,
    required String contactName,
  }) async {
    if (!_canSync(userId)) return;
    final contact = _contacts(userId).doc(FirebaseConfig.documentId(contactName));
    final messages = await contact.collection('messages').get();
    for (final message in messages.docs) {
      await message.reference.delete();
    }
  }

  Future<void> deleteContact({
    required String userId,
    required String name,
  }) async {
    if (!_canSync(userId)) return;
    try {
      final contact = _contacts(userId).doc(FirebaseConfig.documentId(name));
      final messages = await contact.collection('messages').get();
      for (final message in messages.docs) {
        await message.reference.delete();
      }
      await contact.delete();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Contact delete failed: $error');
      }
    }
  }

  Future<List<String>> loadContacts(String userId) async {
    if (!_canSync(userId)) return const [];
    try {
      final snap = await _contacts(userId).get();
      return [
        for (final doc in snap.docs)
          ((doc.data()['name'] as String?) ?? doc.id).trim(),
      ].where((name) => name.isNotEmpty).toList();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Contact load failed: $error');
      }
      return const [];
    }
  }

  Future<List<Map<String, dynamic>>> loadMessages({
    required String userId,
    required String contactName,
  }) async {
    if (!_canSync(userId)) return const [];
    try {
      final snap = await _contacts(userId)
          .doc(FirebaseConfig.documentId(contactName))
          .collection('messages')
          .orderBy('createdAt')
          .get();
      return [
        for (final doc in snap.docs)
          {
            ...doc.data(),
            'cloudId': doc.id,
          },
      ];
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Message load failed: $error');
      }
      return const [];
    }
  }

  Future<String?> saveMessage({
    required String userId,
    required String contactName,
    required String kind,
    required String body,
    required DateTime createdAt,
    bool fromMe = true,
  }) async {
    if (!_canSync(userId)) return null;
    try {
      final contact = _contacts(userId).doc(
        FirebaseConfig.documentId(contactName),
      );
      await contact.set({
        'name': contactName,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      final saved = await contact.collection('messages').add({
        'kind': kind,
        'body': body,
        'fromMe': fromMe,
        'createdAt': createdAt.toIso8601String(),
      });
      return saved.id;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Message save failed: $error');
      }
      return null;
    }
  }

  Future<void> deleteMessage({
    required String userId,
    required String contactName,
    required String cloudId,
  }) async {
    if (!_canSync(userId) || cloudId.isEmpty) return;
    try {
      await _contacts(userId)
          .doc(FirebaseConfig.documentId(contactName))
          .collection('messages')
          .doc(cloudId)
          .delete();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Message delete failed: $error');
      }
    }
  }

  Future<Map<String, dynamic>?> fetchUserPrivacySettings() async {
    final uid = currentAuthUid;
    if (!ready || uid == null || uid.isEmpty) return null;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('user_privacy')
          .doc(uid)
          .get();
      return doc.data();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Privacy settings load failed: $error');
      }
      return null;
    }
  }

  Future<void> saveUserPrivacySettings({
    required String userId,
    required String name,
    required String role,
    required Map<String, dynamic> settings,
  }) async {
    final uid = currentAuthUid;
    final cleanUser = userId.trim().toLowerCase();
    if (!_canSync(cleanUser) || uid == null || uid.isEmpty) return;
    try {
      await FirebaseFirestore.instance.collection('user_privacy').doc(uid).set({
        'authUid': uid,
        'userId': cleanUser,
        'shareOnlineStatus': settings['shareOnlineStatus'] == true,
        'shareLastSeen': settings['shareLastSeen'] == true,
        'profileSearchable': settings['profileSearchable'] == true,
        'contactsOnlyCalls': settings['contactsOnlyCalls'] == true,
        'allowContactRequests': settings['allowContactRequests'] == true,
        'readReceiptsEnabled': settings['readReceiptsEnabled'] == true,
        'externalAiEnabled': settings['externalAiEnabled'] == true,
        'shareDiagnostics': settings['shareDiagnostics'] == true,
        'notifyIncomingCalls': settings['notifyIncomingCalls'] != false,
        'notifyRequests': settings['notifyRequests'] != false,
        'captionScale': settings['captionScale']?.toString() ?? 'medium',
        'highContrastCaptions': settings['highContrastCaptions'] != false,
        'aiConsentAccepted': settings['aiConsentAccepted'] == true,
        if (settings['aiConsentUpdatedAt'] != null)
          'aiConsentUpdatedAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      await syncPublicProfile(
        userId: cleanUser,
        name: name,
        role: role,
        online: settings['shareOnlineStatus'] == true,
        searchable: settings['profileSearchable'] == true,
        allowRequests: settings['allowContactRequests'] == true,
        shareOnline: settings['shareOnlineStatus'] == true,
        shareLastSeen: settings['shareLastSeen'] == true,
      );
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Privacy settings save failed: $error');
      }
    }
  }

  Stream<List<Map<String, dynamic>>> watchBlockedUsers(String authUid) {
    if (!ready || authUid.isEmpty) return const Stream.empty();
    return FirebaseFirestore.instance
        .collection('blocks')
        .where('blockerUid', isEqualTo: authUid)
        .snapshots()
        .map((snap) => [for (final doc in snap.docs) {...doc.data(), 'id': doc.id}]);
  }

  Future<String?> blockCloudUser({
    required String blockerUserId,
    required String targetUserId,
    String targetUid = '',
    String targetName = '',
    String reason = '',
  }) async {
    final uid = currentAuthUid;
    final cleanTarget = targetUserId.trim().toLowerCase().replaceAll('@', '');
    final cleanBlocker = blockerUserId.trim().toLowerCase().replaceAll('@', '');
    if (!ready || uid == null || uid.isEmpty || cleanTarget.isEmpty) {
      return null;
    }
    try {
      var resolvedTargetUid = targetUid.trim();
      var resolvedName = targetName.trim();
      if (resolvedTargetUid.isEmpty) {
        final prof = await fetchPublicProfile(cleanTarget);
        resolvedTargetUid = (prof?['authUid'] as String? ?? '').trim();
        if (resolvedName.isEmpty) {
          resolvedName = (prof?['name'] as String? ?? '').trim();
        }
      }
      if (resolvedTargetUid.isEmpty || resolvedTargetUid == uid) {
        return 'Could not resolve user identity to block on server.';
      }
      final blockId = '${uid}__$resolvedTargetUid';
      await FirebaseFirestore.instance.collection('blocks').doc(blockId).set({
        'blockerUid': uid,
        'blockerUserId': cleanBlocker,
        'blockedUid': resolvedTargetUid,
        'blockedUserId': cleanTarget,
        'blockedName': resolvedName.isEmpty ? cleanTarget : resolvedName,
        'reason': reason.trim().length > 300
            ? reason.trim().substring(0, 300)
            : reason.trim(),
        'clientCreatedAt': DateTime.now().toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      });
      // Disconnect any active contact relationship or request cleanly.
      if (cleanBlocker.isNotEmpty) {
        final pairId = pairIdFor(cleanBlocker, cleanTarget);
        try {
          await _requestDoc(pairId).delete();
        } catch (_) {}
      }
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Block user failed: $error');
      }
      return 'Could not save block to cloud. Check your connection.';
    }
  }

  Future<void> unblockCloudUser({
    required String targetUserId,
    String targetUid = '',
  }) async {
    final uid = currentAuthUid;
    final cleanTarget = targetUserId.trim().toLowerCase().replaceAll('@', '');
    if (!ready || uid == null || uid.isEmpty || cleanTarget.isEmpty) return;
    try {
      var resolvedUid = targetUid.trim();
      if (resolvedUid.isEmpty) {
        final prof = await fetchPublicProfile(cleanTarget);
        resolvedUid = (prof?['authUid'] as String? ?? '').trim();
      }
      if (resolvedUid.isEmpty) return;
      await FirebaseFirestore.instance
          .collection('blocks')
          .doc('${uid}__$resolvedUid')
          .delete();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Unblock user failed: $error');
      }
    }
  }

  Stream<List<Map<String, dynamic>>> watchMySafetyReports(String authUid) {
    if (!ready || authUid.isEmpty) return const Stream.empty();
    return FirebaseFirestore.instance
        .collection('safety_reports')
        .where('reporterUid', isEqualTo: authUid)
        .limit(50)
        .snapshots()
        .map((snap) => [for (final doc in snap.docs) {...doc.data(), 'reportId': doc.id}]);
  }

  Future<String?> submitSafetyReport(Map<String, dynamic> entry) async {
    final uid = currentAuthUid;
    final reportId = entry['reportId']?.toString() ?? '';
    if (!ready || uid == null || uid.isEmpty || reportId.isEmpty) {
      return 'Sign in online to submit cloud report.';
    }
    try {
      await FirebaseFirestore.instance.collection('safety_reports').doc(reportId).set({
        'reportId': reportId,
        'reporterUid': uid,
        'reporterUserId': (entry['ownerId']?.toString() ?? '').trim(),
        'category': entry['category']?.toString() ?? 'other',
        'targetType': entry['targetType']?.toString() ?? 'user',
        'targetUserId': entry['targetUserId']?.toString() ?? '',
        if ((entry['targetUid']?.toString() ?? '').isNotEmpty)
          'targetUid': entry['targetUid'].toString(),
        if ((entry['targetMessageId']?.toString() ?? '').isNotEmpty)
          'targetMessageId': entry['targetMessageId'].toString(),
        if ((entry['targetCallId']?.toString() ?? '').isNotEmpty)
          'targetCallId': entry['targetCallId'].toString(),
        'description': entry['description']?.toString() ?? '',
        if ((entry['evidenceSnippet']?.toString() ?? '').isNotEmpty)
          'evidenceSnippet': entry['evidenceSnippet'].toString(),
        'status': 'submitted',
        'clientCreatedAt':
            entry['createdAt']?.toString() ?? DateTime.now().toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Safety report failed: $error');
      }
      return 'Report could not reach server.';
    }
  }

  Future<String?> submitFeedbackReport({
    required String reportId,
    required String reporterUserId,
    required String kind,
    required String title,
    required String description,
    required bool includeDiagnostics,
    String diagnosticsSummary = '',
  }) async {
    final uid = currentAuthUid;
    if (!ready || uid == null || uid.isEmpty || reportId.isEmpty) {
      return 'Sign in online to submit cloud feedback.';
    }
    try {
      await FirebaseFirestore.instance.collection('feedback_reports').doc(reportId).set({
        'reportId': reportId,
        'reporterUid': uid,
        'reporterUserId': reporterUserId,
        'kind': kind == 'bug' ? 'bug' : 'feedback',
        'title': title,
        'description': description,
        'appVersion': '1.0.0+1',
        'includeDiagnostics': includeDiagnostics,
        if (includeDiagnostics && diagnosticsSummary.isNotEmpty)
          'diagnosticsSummary': diagnosticsSummary,
        'clientCreatedAt': DateTime.now().toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      });
      return null;
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Feedback upload failed: $error');
      }
      return 'Could not submit feedback online.';
    }
  }

  Future<String?> deleteAccountAndData(
    String userId, {
    String? reauthPassword,
    bool useGoogleReauth = false,
  }) async {
    if (!_canSync(userId)) return null;
    final cleaned = userId.trim().toLowerCase();
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return null;
    try {
      if (reauthPassword != null &&
          reauthPassword.isNotEmpty &&
          user.email != null &&
          user.email!.isNotEmpty) {
        final cred = EmailAuthProvider.credential(
          email: user.email!,
          password: reauthPassword,
        );
        await user.reauthenticateWithCredential(cred);
      } else if (useGoogleReauth && kIsWeb) {
        await user.reauthenticateWithPopup(GoogleAuthProvider());
      }
      final uid = user.uid;
      final contactDocs = await _contacts(cleaned).get();
      for (final contactDoc in contactDocs.docs) {
        final msgs = await contactDoc.reference.collection('messages').get();
        for (final msg in msgs.docs) {
          await msg.reference.delete();
        }
        await contactDoc.reference.delete();
      }
      try {
        await FirebaseFirestore.instance.collection('user_privacy').doc(uid).delete();
      } catch (_) {}
      try {
        await _publicProfileDoc(cleaned).delete();
      } catch (_) {}
      try {
        await _handleDoc(cleaned).delete();
      } catch (_) {}
      await _userDoc(cleaned).delete();
      await user.delete();
      return null;
    } on FirebaseAuthException catch (error) {
      if (error.code == 'requires-recent-login') {
        return 'Recent authentication is required before deleting your account. Please enter your password or sign in again, then retry.';
      }
      if (error.code == 'wrong-password' || error.code == 'invalid-credential') {
        return 'Incorrect password. Reauthentication is required before deleting your account.';
      }
      return error.message ?? 'Could not complete cloud account deletion.';
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[CloudDatabase] Account delete failed: $error');
      }
      return 'Local data cleared, but cloud deletion failed.';
    }
  }
}
