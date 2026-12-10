import 'secure_api.dart';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../config/api_config.dart';
import '../models/app_user.dart';
import '../models/user_role.dart';
import 'app_session_service.dart';

/// Result returned by [AuthService] after a successful auth call.
class AuthResult {
  const AuthResult({required this.user, this.token});

  final AppUser user;
  final String? token;
}

/// Thrown when Firebase or the Postgres sync layer rejects the request.
class AuthException implements Exception {
  AuthException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() => message;
}

/// Split-auth client:
/// 1) Firebase Auth for credentials
/// 2) `app_mobile_backend` → PostgreSQL `Users` for profile/role
class AuthService {
  AuthService({
    http.Client? client,
    String? baseUrl,
    FirebaseAuth? firebaseAuth,
  }) : _client = client ?? http.Client(),
       _baseUrl = baseUrl ?? ApiConfig.baseUrl,
       _firebaseAuth = firebaseAuth ?? FirebaseAuth.instance;

  static final AuthService instance = AuthService();

  final http.Client _client;
  final String _baseUrl;
  final FirebaseAuth _firebaseAuth;
  String? _workingBaseUrl;

  Future<User?> restoredUser() => _firebaseAuth.authStateChanges().first;

  Future<String> requestPasswordReset(String email) async {
    final body = await _requestAuth('/auth/forgot-password', {
      'email': email.trim().toLowerCase(),
    }, signedIn: false);
    final message = body['message'];
    if (message is! String || message.isEmpty) {
      throw AuthException(
        'The reset request could not be confirmed. Try again.',
      );
    }
    return message;
  }

  Future<bool> sendVerificationEmail() async {
    final body = await _requestAuth('/auth/email-verification', {});
    return switch (body['status']) {
      'sent' => true,
      'already_verified' => false,
      _ => throw AuthException(
        'Verification email status could not be confirmed.',
      ),
    };
  }

  Future<AuthResult> completeVerification() async {
    final current = _firebaseAuth.currentUser;
    if (current == null) throw AuthException('Sign in again to continue.');
    try {
      await current.reload();
      final refreshed = _firebaseAuth.currentUser;
      if (refreshed == null || refreshed.uid != current.uid) {
        throw AuthException('Account changed. Sign in again to continue.');
      }
      if (!refreshed.emailVerified) throw _verificationRequired();
      return await _postAuth('/auth/login', {}, forceRefresh: true);
    } on FirebaseAuthException catch (error) {
      throw AuthException(_mapFirebaseError(error), code: error.code);
    }
  }

  Future<void> storeVerifiedSession(AuthResult result) async {
    final user = result.user;
    await AppSessionService.instance.loginSession(
      userEmail: user.email,
      userRole: user.role,
      id: user.userId,
    );
    await AppSessionService.instance.updateProfileCache(
      name: user.name,
      phone: user.phone,
      profilePicture: user.profilePicture,
      profileComplete:
          user.name?.trim().isNotEmpty == true &&
          user.phone?.trim().isNotEmpty == true,
    );
  }

  AuthException _verificationRequired() => AuthException(
    'Verify your email address to continue.',
    code: 'email_not_verified',
  );

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final user = _firebaseAuth.currentUser;
    final email = user?.email;
    if (user == null || email == null) {
      throw AuthException('Sign in again to change your password.');
    }
    try {
      await user.reauthenticateWithCredential(
        EmailAuthProvider.credential(email: email, password: currentPassword),
      );
      final token = await user.getIdToken(true);
      if (_firebaseAuth.currentUser?.uid != user.uid) {
        throw AuthException('Account changed. Sign in again to continue.');
      }
      final api = SecureApi(
        client: _client,
        idToken: () async => token,
        bases: _workingBaseUrl != null
            ? [_workingBaseUrl!]
            : _baseUrl == ApiConfig.baseUrl
            ? ApiConfig.candidateBaseUrls
            : [_baseUrl],
      );
      try {
        await api.request('POST', '/auth/change-password', {
          'password': newPassword,
        });
      } on SecureApiException catch (e) {
        throw AuthException(e.message, statusCode: e.status, code: e.code);
      }
      // Admin password updates revoke the previous Firebase session.
      try {
        await _firebaseAuth.signInWithEmailAndPassword(
          email: email,
          password: newPassword,
        );
      } on FirebaseAuthException {
        throw AuthException(
          'Password updated. Sign in again using your new password.',
          code: 'password_updated_sign_in_required',
        );
      }
    } on FirebaseAuthException catch (e) {
      throw AuthException(
        [
              'wrong-password',
              'invalid-credential',
              'invalid-login-credentials',
            ].contains(e.code)
            ? 'Current password is incorrect.'
            : _mapFirebaseError(e),
        code: e.code,
      );
    }
  }

  /// Step A: Firebase createUser → Step B: Postgres profile sync.
  Future<AuthResult> register({
    required String email,
    required String password,
    required UserRole role,
    String? name,
    String? phone,
    String? profilePicture,
  }) async {
    await AppSessionService.instance.pendingLogout;
    final normalizedEmail = email.trim().toLowerCase();

    late final UserCredential credential;
    try {
      credential = await _firebaseAuth.createUserWithEmailAndPassword(
        email: normalizedEmail,
        password: password,
      );
    } on FirebaseAuthException catch (e) {
      // Account exists in Firebase from a previous half-finished signup —
      // sign in and continue syncing the Postgres profile.
      if (e.code == 'email-already-in-use') {
        try {
          credential = await _firebaseAuth.signInWithEmailAndPassword(
            email: normalizedEmail,
            password: password,
          );
        } on FirebaseAuthException catch (signInError) {
          throw AuthException(
            _mapFirebaseError(signInError),
            code: signInError.code,
          );
        }
      } else {
        throw AuthException(_mapFirebaseError(e), code: e.code);
      }
    }

    final firebaseUser = credential.user;
    if (firebaseUser == null || firebaseUser.uid.isEmpty) {
      throw AuthException('Firebase did not return a user after sign-up.');
    }

    final firebaseUid = firebaseUser.uid;

    // Registration also stores a separate server-generated password hash.
    final payload = <String, dynamic>{
      'firebase_uid': firebaseUid,
      'firebaseUid': firebaseUid, // camelCase alias for compatibility
      'email': normalizedEmail,
      'password': password,
      'role': role.backendValue, // 'caregiver' | 'visually_impaired'
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (phone != null && phone.trim().isNotEmpty) 'phone': phone.trim(),
      if (profilePicture != null && profilePicture.trim().isNotEmpty)
        'profile_picture': profilePicture.trim(),
    };

    try {
      final result = await _postAuth('/auth/register', payload);
      if (!firebaseUser.emailVerified) throw _verificationRequired();
      return result;
    } on AuthException catch (e) {
      // Profile already in Postgres — treat as success and load it.
      if (e.statusCode == 409 && firebaseUser.emailVerified) {
        return _postAuth('/auth/login', {'firebase_uid': firebaseUid});
      }
      // An uncertain server outcome must never delete an authenticated account.
      // Retrying with the same Firebase identity reconciles the profile.
      rethrow;
    }
  }

  /// Signs out of Firebase Auth (used when Postgres role lookup fails).
  Future<void> signOut({bool recordActivity = false}) async {
    if (recordActivity) {
      try {
        await _requestAuth(
          '/auth/logout',
          {},
        ).timeout(const Duration(seconds: 2));
      } catch (_) {
        // An offline audit entry must never prevent Firebase sign-out.
      }
    }
    await _firebaseAuth.signOut();
  }

  /// Step A: Firebase signIn → Step B: SELECT profile by firebase_uid.
  Future<AuthResult> login({
    required String email,
    required String password,
  }) async {
    await AppSessionService.instance.pendingLogout;
    late final UserCredential credential;
    try {
      credential = await _firebaseAuth.signInWithEmailAndPassword(
        email: email.trim().toLowerCase(),
        password: password,
      );
    } on FirebaseAuthException catch (e) {
      throw AuthException(_mapFirebaseError(e), code: e.code);
    }

    final firebaseUid = credential.user?.uid;
    if (firebaseUid == null || firebaseUid.isEmpty) {
      throw AuthException('Firebase did not return a user after login.');
    }
    if (credential.user?.emailVerified != true) throw _verificationRequired();

    return _postAuth('/auth/login', {
      'firebase_uid': firebaseUid,
      'firebaseUid': firebaseUid,
      'email': email.trim().toLowerCase(),
    });
  }

  Future<AuthResult> _postAuth(
    String path,
    Map<String, dynamic> payload, {
    bool forceRefresh = false,
  }) async {
    final body = await _requestAuth(path, payload, forceRefresh: forceRefresh);
    final userRaw = body['user'] ?? body['data'] ?? body;
    try {
      final user = AppUser.fromJson(_asStringKeyMap(userRaw));
      final token = (body['token'] ?? body['access_token'])?.toString();
      return AuthResult(user: user, token: token);
    } on FormatException catch (e) {
      throw AuthException(e.message);
    }
  }

  Future<Map<String, dynamic>> _requestAuth(
    String path,
    Map<String, dynamic> payload, {
    bool forceRefresh = false,
    bool signedIn = true,
  }) async {
    final current = signedIn ? _firebaseAuth.currentUser : null;
    final idToken = await current?.getIdToken(forceRefresh);
    if (signedIn && (idToken == null || idToken.isEmpty)) {
      throw AuthException('Sign in again to continue.');
    }
    final encoded = jsonEncode(payload);
    final bases = _workingBaseUrl != null
        ? <String>[_workingBaseUrl!]
        : (_baseUrl == ApiConfig.baseUrl
              ? ApiConfig.candidateBaseUrls
              : <String>[_baseUrl]);

    late final http.Response response;
    Object? lastError;

    for (final base in bases) {
      if (signedIn && _firebaseAuth.currentUser?.uid != current?.uid) {
        throw AuthException('Account changed. Sign in again to continue.');
      }
      final uri = Uri.parse('$base$path');
      if (kReleaseMode && uri.scheme != 'https') {
        throw AuthException(
          'HTTPS is required. Configure a secure API endpoint.',
        );
      }
      try {
        final attempt = await _client
            .post(
              uri,
              headers: {
                if (idToken != null) 'Authorization': 'Bearer $idToken',
                'Content-Type': 'application/json; charset=UTF-8',
                'Accept': 'application/json',
              },
              body: encoded,
            )
            .timeout(
              Duration(seconds: path == '/auth/email-verification' ? 25 : 12),
            );
        _workingBaseUrl = base;
        SecureApi.preferredBase = base;
        response = attempt;
        lastError = null;
        break;
      } on Exception catch (e) {
        lastError = e;
      }
    }

    if (lastError != null) {
      throw AuthException(
        kIsWeb
            ? 'Cannot reach the account server. Check that the backend is running '
                  'and permits this browser address (CORS), then retry.'
            : 'Cannot reach the account server. Check the backend address and '
                  'network connection, then retry.',
        code: 'auth_server_unreachable',
      );
    }
    if (signedIn && _firebaseAuth.currentUser?.uid != current?.uid) {
      throw AuthException('Account changed. Sign in again to continue.');
    }

    final body = _decodeBody(response.body);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message =
          (body['message'] ??
                  body['error'] ??
                  'Authentication failed (${response.statusCode})')
              .toString();
      throw AuthException(
        message,
        statusCode: response.statusCode,
        code: body['code']?.toString(),
      );
    }

    return body;
  }

  Map<String, dynamic> _asStringKeyMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    throw const FormatException('Invalid user payload from server.');
  }

  String _mapFirebaseError(FirebaseAuthException e) {
    return switch (e.code) {
      'email-already-in-use' => 'This email is already registered.',
      'weak-password' => 'Password is too weak. Use at least 6 characters.',
      'invalid-email' => 'Enter a valid email address.',
      'user-not-found' => 'No account found for this email.',
      'wrong-password' => 'Incorrect password. Please try again.',
      'invalid-credential' => 'Email or password is incorrect.',
      'too-many-requests' => 'Too many attempts. Please try again later.',
      'network-request-failed' =>
        'Network error. Check your internet connection.',
      _ => e.message ?? 'Authentication failed (${e.code}).',
    };
  }

  Map<String, dynamic> _decodeBody(String raw) {
    if (raw.trim().isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return {'data': decoded};
    } on FormatException {
      throw AuthException('Invalid authentication service response.');
    }
  }
}
