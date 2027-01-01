import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/failures.dart';
import '../../../core/storage/local_storage_service.dart';
import '../../../models/farm/farm_profile_model.dart';
import '../../../models/user/user_model.dart';
import '../../../repositories/farm/farm_repository.dart';
import '../../../repositories/auth/auth_repository.dart';
import '../../../services/auth/auth_service.dart';
import '../../../services/otp/otp_service.dart';
import 'auth_state.dart';

final authServiceProvider = Provider<AuthService>(
  (ref) => FirebaseAuthService(ref.watch(localStorageServiceProvider)),
);

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepositoryImpl(ref.watch(authServiceProvider)),
);

final authControllerProvider = StateNotifierProvider<AuthController, AuthState>(
  (ref) => AuthController(
    ref.watch(authRepositoryProvider),
    ref.watch(otpServiceProvider),
    ref.watch(localStorageServiceProvider),
    ref.watch(farmRepositoryProvider),
  ),
);

class AuthController extends StateNotifier<AuthState> {
  final AuthRepository _repository;
  final LocalStorageService _storage;
  final FarmRepository _farmRepository;

  AuthController(
    this._repository,
    OtpService unusedOtpService,
    this._storage,
    this._farmRepository,
  ) : super(AuthState.initial()) {
    checkSession();
  }


  Future<void> _migrateLegacyOnboarding(String uid) async {
    if (!_storage.hasCompletedOnboarding() || _storage.hasPhaseBMigrated()) {
      return;
    }

    final raw = _storage.raw.getString('phase25_profile_$uid');
    if (raw == null || raw.isEmpty) return;

    try {
      final profile = FarmProfileModel.fromJson(raw);
      final phaseBComplete =
          profile.landSurveyNumber.trim().isNotEmpty &&
          profile.arecanutCultivationType.trim().isNotEmpty &&
          profile.soilType.trim().isNotEmpty;

      await _storage.setCompletedPhaseA(true);
      await _storage.setCompletedPhaseB(phaseBComplete);
      await _storage.setPhaseBMigrated(true);
    } catch (_) {
      return;
    }
  }

  Future<void> _syncOnboardingStateFromFirestore(String uid) async {
    // Local onboarding flags can be lost when browser storage is cleared or
    // can be stale after an older app version. A saved farm is authoritative
    // evidence that this user completed Phase B.
    try {
      final farms = await _farmRepository.getFarms(uid);
      if (farms.isEmpty) return;
      await _storage.setCompletedPhaseA(true);
      await _storage.setCompletedPhaseB(true);
      await _storage.setOnboardingCompleted(true);
      await _storage.setPhaseBMigrated(true);
    } catch (_) {
      // Do not block authentication when Firestore is temporarily unavailable.
    }
  }

  Future<void> checkSession() async {
    state = AuthState.loading();
    try {
      final user = await _repository.getSavedSession();
      if (user != null && _storage.isAuthenticated()) {
        await _migrateLegacyOnboarding(user.uid);
        await _syncOnboardingStateFromFirestore(user.uid);
        state = AuthState.authenticated(user);
      } else {
        state = AuthState.unauthenticated();
      }
    } catch (_) {
      state = AuthState.unauthenticated();
    }
  }

  Future<bool> signUp({
    required String name,
    required String email,
    required String phone,
    required String password,
  }) async {
    state = AuthState.loading();
    try {
      final user = await _repository.signUp(
        name: name,
        email: email,
        phone: phone,
        password: password,
      );
      // A signup is the only flow that should enter onboarding.
      await _storage.setOnboardingRequired(true);
      await _migrateLegacyOnboarding(user.uid);
      await _syncOnboardingStateFromFirestore(user.uid);
      state = AuthState.authenticated(user);
      return true;
    } on Failure catch (f) {
      state = AuthState.error(f.message);
      return false;
    } catch (e) {
      state = AuthState.error('Unable to register. Check your connection and try again.');
      return false;
    }
  }

  Future<bool> login({required String email, required String password}) async {
    state = AuthState.loading();
    try {
      final user = await _repository.login(email: email, password: password);
      // Existing-user login uses Firebase authentication directly.
      await _storage.setOnboardingRequired(false);
      await _migrateLegacyOnboarding(user.uid);
      await _syncOnboardingStateFromFirestore(user.uid);
      state = AuthState.authenticated(user);
      return true;
    } on Failure catch (f) {
      state = AuthState.error(f.message);
      return false;
    } catch (e) {
      state = AuthState.error('Unable to sign in. Check your email, password and connection.');
      return false;
    }
  }

  Future<bool> signInWithGoogle() async {
    state = AuthState.loading();
    try {
      final user = await _repository.signInWithGoogle();
      // Google sign-in is treated as an existing-user login. New users can
      // still start onboarding from the dashboard's farm management flow.
      await _storage.setOnboardingRequired(false);
      await _migrateLegacyOnboarding(user.uid);
      await _syncOnboardingStateFromFirestore(user.uid);
      state = AuthState.authenticated(user);
      return true;
    } on Failure catch (f) {
      state = AuthState.error(f.message);
      return false;
    } on FirebaseAuthException catch (e) {
      // Closing the Google popup is a cancellation, not an application failure.
      if (e.code == 'popup-closed-by-user' ||
          e.code == 'cancelled-popup-request') {
        state = AuthState.unauthenticated();
        return false;
      }
      state = AuthState.error(_googleSignInErrorMessage(e));
      return false;
    } catch (e) {
      state = AuthState.error('Unable to sign in with Google. Try email sign-in or retry.');
      return false;
    }
  }

  String _googleSignInErrorMessage(FirebaseAuthException authError) {
    switch (authError.code) {
      case 'unauthorized-domain':
        return 'This domain is not authorized for Google sign-in. Add the current hostname in Firebase Authentication settings.';
      case 'operation-not-allowed':
        return 'Google sign-in is disabled for this Firebase project.';
      case 'popup-blocked':
        return 'Your browser blocked the Google sign-in popup. Allow popups and try again.';
      case 'network-request-failed':
        return 'A network error interrupted Google sign-in. Check your connection and retry.';
      default:
        return 'Google sign-in failed (${authError.code}). Please try again.';
    }
  }

  // Legacy callers cannot generate or verify OTPs after feature removal.
  Future<String?> sendLoginOtp({String? overridePhone}) async => null;
  Future<bool> verifyOtpAndLogin(String code, {String? overridePhone}) async => false;
  Future<String?> sendPhoneChangeOtp(String newPhone) async => null;
  Future<bool> verifyPhoneChangeOtp(String newPhone, String code) async => false;
  Duration? canResendOtp() => null;
  bool isOtpLocked() => false;
  Duration? remainingLockout() => null;

  Future<void> updateContactPhone(String phone) async {
    final current = state.user;
    if (current == null || state.status != AuthStatus.authenticated) {
      throw StateError('Sign in before updating your contact details.');
    }
    if (current.phone.trim() == phone.trim()) return;
    final updated = current.copyWith(
      phone: phone.trim(),
      isPhoneVerified: false,
      clearPhoneOtp: true,
      updatedAt: DateTime.now(),
    );
    await _repository.updateCurrentUser(updated);
    state = AuthState.authenticated(updated);
  }

  Future<bool> sendPasswordResetEmail(String email) async {
    state = state.copyWith(status: AuthStatus.loading);
    try {
      await _repository.sendPasswordResetEmail(email);
      state = state.copyWith(
        status: state.user != null
            ? AuthStatus.authenticated
            : AuthStatus.unauthenticated,
        successMessage:
            'Password reset link sent to $email. Please check your inbox.',
      );
      return true;
    } on Failure catch (f) {
      state = AuthState.error(f.message);
      return false;
    }
  }

  Future<void> resendVerificationEmail() async {
    try {
      await _repository.sendEmailVerification();
      state = state.copyWith(
        successMessage: 'Verification email resent successfully.',
      );
    } catch (_) {
      state = state.copyWith(
        errorMessage: 'Failed to resend verification email.',
      );
    }
  }

  Future<void> logout() async {
    state = AuthState.loading();

    // Logging out must not erase onboarding progress. Those flags describe
    // the user's completed setup, not the authentication session. Clearing
    // them here caused an existing user to be sent back to onboarding after
    // every subsequent login.
    await _storage.setOtpVerified(false);
    await _repository.logout();

    state = AuthState.unauthenticated();
  }

  void clearMessages() =>
      state = state.copyWith(errorMessage: null, successMessage: null);
}
