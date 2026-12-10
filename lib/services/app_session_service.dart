import 'dart:convert';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/onboarding_data.dart';
import '../models/user_role.dart';
import 'breadcrumb_service.dart';
import 'navigator_location_service.dart';
import 'auth_service.dart';
import 'notification_service.dart';
import 'vi_navigation_session.dart';
import 'live_location_service.dart';

/// Persists auth session and onboarding state locally.
/// Ready to sync with the PostgreSQL-backed auth API.
class AppSessionService extends ChangeNotifier {
  AppSessionService._();

  static final AppSessionService instance = AppSessionService._();

  static const _keyLoggedIn = 'isLoggedIn';
  static const _keyOnboardingComplete = 'onboardingComplete';
  static const _keyRole = 'userRole';
  static const _keyEmail = 'userEmail';
  static const _keyUserId = 'userId';
  static const _keyAuthToken = 'authToken';
  static const _keyOnboardingData = 'onboardingData';
  static const _keyDisplayName = 'displayName';
  static const _keyPhone = 'userPhone';
  static const _keyProfilePicture = 'profilePicture';
  static const _keyProfileComplete = 'profileComplete';

  int identityRevision = 0;
  Future<void>? _logoutFuture;

  /// New authentication must not race the previous Firebase sign-out or storage clear.
  Future<void> get pendingLogout => _logoutFuture ?? Future<void>.value();
  bool _initialized = false;
  bool isLoggedIn = false;
  bool onboardingComplete = false;
  UserRole? role;
  String? email;
  String? userId;
  String? authToken;
  String? displayName;
  String? phone;
  String? profilePicture;
  bool profileComplete = false;
  OnboardingSetupData setupData = const OnboardingSetupData();

  bool get isInitialized => _initialized;

  /// True when lazy-signup fields still need completion.
  bool get needsProfileCompletion => isLoggedIn && !profileComplete;

  Future<void> init({String? verifiedEmail}) async {
    if (_initialized) return;

    final prefs = await SharedPreferences.getInstance();
    final savedEmail = prefs.getString(_keyEmail);
    isLoggedIn =
        (prefs.getBool(_keyLoggedIn) ?? false) &&
        verifiedEmail != null &&
        savedEmail?.toLowerCase() == verifiedEmail.toLowerCase();
    onboardingComplete = prefs.getBool(_keyOnboardingComplete) ?? false;
    role = UserRole.fromStorage(prefs.getString(_keyRole));
    email = savedEmail;
    userId = prefs.getString(_keyUserId);
    authToken = null;
    await prefs.remove(_keyAuthToken);
    await prefs.remove('local_users_v1');
    displayName = prefs.getString(_keyDisplayName);
    phone = prefs.getString(_keyPhone);
    profilePicture = prefs.getString(_keyProfilePicture);
    profileComplete = prefs.getBool(_keyProfileComplete) ?? false;

    final rawData = prefs.getString(_keyOnboardingData);
    if (rawData != null) {
      try {
        final map = jsonDecode(rawData) as Map<String, dynamic>;
        setupData = _parseSetupData(map);
      } catch (_) {
        setupData = const OnboardingSetupData();
      }
    }

    _initialized = true;
    notifyListeners();
  }

  Future<void> registerSession({
    required String userEmail,
    required UserRole userRole,
    String? id,
    String? token,
  }) async {
    await pendingLogout;
    final prefs = await SharedPreferences.getInstance();
    identityRevision++;
    LiveLocationService.instance.sharingEnabled = false;
    NavigatorLocationService.instance.stopTracking(clearLocation: true);
    if (userId != id || email != userEmail || !isLoggedIn) {
      displayName = null;
      phone = null;
      profilePicture = null;
      profileComplete = false;
      onboardingComplete = false;
      setupData = const OnboardingSetupData();
      for (final key in [
        _keyDisplayName,
        _keyPhone,
        _keyProfilePicture,
        _keyProfileComplete,
        _keyOnboardingComplete,
        _keyOnboardingData,
      ]) {
        await prefs.remove(key);
      }
      NotificationService.instance.reset();
      ViNavigationSession.instance.setNavigating(false);
    }
    isLoggedIn = true;
    onboardingComplete = false;
    role = userRole;
    email = userEmail;
    userId = id;
    authToken = null;
    setupData = const OnboardingSetupData();

    await prefs.setBool(_keyLoggedIn, true);
    await prefs.setBool(_keyOnboardingComplete, false);
    await prefs.setString(_keyRole, userRole.storageValue);
    await prefs.setString(_keyEmail, userEmail);
    await _persistIdentity(prefs, id: id, token: token);
    await _saveSetupData(prefs);

    notifyListeners();
  }

  Future<void> loginSession({
    required String userEmail,
    required UserRole userRole,
    String? id,
    String? token,
  }) async {
    await pendingLogout;
    final prefs = await SharedPreferences.getInstance();
    identityRevision++;
    LiveLocationService.instance.sharingEnabled = false;
    NavigatorLocationService.instance.stopTracking(clearLocation: true);
    if (userId != id || email != userEmail || !isLoggedIn) {
      displayName = null;
      phone = null;
      profilePicture = null;
      profileComplete = false;
      onboardingComplete = false;
      setupData = const OnboardingSetupData();
      for (final key in [
        _keyDisplayName,
        _keyPhone,
        _keyProfilePicture,
        _keyProfileComplete,
        _keyOnboardingComplete,
        _keyOnboardingData,
      ]) {
        await prefs.remove(key);
      }
      NotificationService.instance.reset();
      ViNavigationSession.instance.setNavigating(false);
    }
    isLoggedIn = true;
    role = userRole;
    email = userEmail;
    userId = id;
    authToken = null;

    await prefs.setBool(_keyLoggedIn, true);
    await prefs.setString(_keyRole, userRole.storageValue);
    await prefs.setString(_keyEmail, userEmail);
    await _persistIdentity(prefs, id: id, token: token);

    notifyListeners();
  }

  Future<void> _persistIdentity(
    SharedPreferences prefs, {
    String? id,
    String? token,
  }) async {
    if (id != null) {
      await prefs.setString(_keyUserId, id);
    } else {
      await prefs.remove(_keyUserId);
    }
    // Bearer credentials belong to Firebase's SDK-managed session.
    await prefs.remove(_keyAuthToken);
  }

  Future<void> updateSetupData(OnboardingSetupData data) async {
    setupData = data;
    final prefs = await SharedPreferences.getInstance();
    await _saveSetupData(prefs);
    notifyListeners();
  }

  Future<void> completeOnboarding() async {
    onboardingComplete = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyOnboardingComplete, true);
    notifyListeners();
  }

  Future<void> updateProfileCache({
    int? expectedIdentityRevision,
    String? name,
    String? phone,
    String? profilePicture,
    bool? profileComplete,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (expectedIdentityRevision != null &&
        expectedIdentityRevision != identityRevision) {
      return;
    }
    if (name != null) {
      displayName = name;
      await prefs.setString(_keyDisplayName, name);
    }
    if (expectedIdentityRevision != null &&
        expectedIdentityRevision != identityRevision) {
      return;
    }
    if (phone != null) {
      this.phone = phone;
      await prefs.setString(_keyPhone, phone);
    }
    if (expectedIdentityRevision != null &&
        expectedIdentityRevision != identityRevision) {
      return;
    }
    if (profilePicture != null) {
      this.profilePicture = profilePicture;
      // Large data URLs can exceed SharedPreferences limits — keep in memory
      // and only persist shorter http(s) URLs / small payloads.
      if (!profilePicture.startsWith('data:') ||
          profilePicture.length < 350000) {
        await prefs.setString(_keyProfilePicture, profilePicture);
      } else {
        await prefs.remove(_keyProfilePicture);
      }
    }
    if (expectedIdentityRevision != null &&
        expectedIdentityRevision != identityRevision) {
      return;
    }
    if (profileComplete != null) {
      this.profileComplete = profileComplete;
      await prefs.setBool(_keyProfileComplete, profileComplete);
    }
    notifyListeners();
  }

  Future<void> logout({
    Future<void> Function()? signOut,
    Future<void> Function()? cleanupTracking,
  }) {
    if (_logoutFuture != null) return _logoutFuture!;
    final completion = Completer<void>();
    final recordActivity = isLoggedIn;
    _logoutFuture = completion.future;
    identityRevision++;
    final revision = identityRevision;
    isLoggedIn = false;
    onboardingComplete = false;
    profileComplete = false;
    displayName = null;
    phone = null;
    profilePicture = null;
    email = null;
    userId = null;
    authToken = null;
    role = null;
    setupData = const OnboardingSetupData();
    LiveLocationService.instance.sharingEnabled = false;
    NavigatorLocationService.instance.stopTracking(clearLocation: true);
    NotificationService.instance.reset();
    ViNavigationSession.instance.setNavigating(false);
    notifyListeners();

    // Firebase and local storage are critical; neither waits for GPS/cloud cleanup.
    final signingOut = Future<void>.sync(
      () =>
          signOut?.call() ??
          AuthService.instance.signOut(recordActivity: recordActivity),
    );
    final clearingStorage = _clearStoredSession();
    unawaited(
      Future<void>.sync(() async {
        await (cleanupTracking ??
            () => BreadcrumbService.instance.stop(rememberPause: false))();
        if (identityRevision == revision && !isLoggedIn) {
          await BreadcrumbService.instance.recorder?.openAccount(null);
        }
      }).catchError((Object _) {
        debugPrint('Track cleanup unavailable after logout.');
      }),
    );
    Future.wait([signingOut, clearingStorage]).then(
      (_) {
        _logoutFuture = null;
        completion.complete();
      },
      onError: (Object error, StackTrace stack) {
        _logoutFuture = null;
        completion.completeError(error, stack);
      },
    );
    return completion.future;
  }

  Future<void> _clearStoredSession() async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      for (final key in [
        _keyLoggedIn,
        _keyOnboardingComplete,
        _keyRole,
        _keyEmail,
        _keyUserId,
        _keyAuthToken,
        _keyOnboardingData,
        _keyDisplayName,
        _keyPhone,
        _keyProfilePicture,
        _keyProfileComplete,
      ])
        prefs.remove(key),
    ]);
  }

  Future<void> _saveSetupData(SharedPreferences prefs) async {
    final map = {
      'smartCanePaired': setupData.smartCanePaired,
      'smartCaneSkipped': setupData.smartCaneSkipped,
      'emergencyContacts': setupData.emergencyContacts
          .map((c) => c.toJson())
          .toList(),
      'locationGranted': setupData.locationGranted,
      'notificationsGranted': setupData.notificationsGranted,
      'tutorialSkipped': setupData.tutorialSkipped,
      'accessibility': setupData.accessibility.toJson(),
    };
    await prefs.setString(_keyOnboardingData, jsonEncode(map));
  }

  OnboardingSetupData _parseSetupData(Map<String, dynamic> map) {
    final contactsRaw = map['emergencyContacts'] as List<dynamic>? ?? [];
    return OnboardingSetupData(
      smartCanePaired: map['smartCanePaired'] as bool? ?? false,
      smartCaneSkipped: map['smartCaneSkipped'] as bool? ?? false,
      emergencyContacts: contactsRaw
          .map((e) => EmergencyContact.fromJson(e as Map<String, dynamic>))
          .toList(),
      locationGranted: map['locationGranted'] as bool? ?? false,
      notificationsGranted: map['notificationsGranted'] as bool? ?? false,
      tutorialSkipped: map['tutorialSkipped'] as bool? ?? false,
      accessibility: AccessibilityPreferences.fromJson(
        map['accessibility'] as Map<String, dynamic>? ?? {},
      ),
    );
  }
}
