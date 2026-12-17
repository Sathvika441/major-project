import 'package:flutter_test/flutter_test.dart';
import 'package:major_proj_1/features/auth/controllers/auth_state.dart';
import 'package:major_proj_1/models/user/user_model.dart';

void main() {
  final user = UserModel(
    uid: 'test-owner',
    name: 'Farmer',
    email: 'farmer@example.com',
    phone: '9000000000',
    createdAt: DateTime.utc(2026, 1, 1),
  );

  test('initial and loading states do not claim authentication', () {
    expect(AuthState.initial().status, AuthStatus.initial);
    expect(AuthState.initial().user, isNull);
    expect(AuthState.loading().status, AuthStatus.loading);
  });

  test('authenticated state preserves user identity', () {
    final state = AuthState.authenticated(user);
    expect(state.status, AuthStatus.authenticated);
    expect(state.user?.uid, 'test-owner');
  });

  test('OTP pending stores purpose and phone', () {
    final state = AuthState.otpVerificationPending(
      user: user, phone: '9000000000', forPurpose: 'signup',
    );
    expect(state.status, AuthStatus.otpVerificationPending);
    expect(state.pendingOtpPhone, '9000000000');
    expect(state.pendingOtpFor, 'signup');
    expect(state.user, user);
  });

  test('OTP pending defaults to login purpose', () {
    final state = AuthState.otpVerificationPending(
      user: user, phone: '9000000000',
    );
    expect(state.pendingOtpFor, 'login');
  });

  test('error and unauthenticated states keep readable messages', () {
    expect(AuthState.error('Network unavailable').errorMessage,
        'Network unavailable');
    final signedOut = AuthState.unauthenticated('Signed out');
    expect(signedOut.status, AuthStatus.unauthenticated);
    expect(signedOut.user, isNull);
    expect(signedOut.errorMessage, 'Signed out');
  });

  test('copyWith can change status, success and error messages', () {
    final state = AuthState.authenticated(user).copyWith(
      status: AuthStatus.loading,
      successMessage: 'Saving',
      errorMessage: 'Retry',
    );
    expect(state.status, AuthStatus.loading);
    expect(state.user, user);
    expect(state.successMessage, 'Saving');
    expect(state.errorMessage, 'Retry');
  });

  test('copyWith supports clearing old user-facing messages', () {
    final state = const AuthState(
      status: AuthStatus.error,
      errorMessage: 'Old error',
      successMessage: 'Old success',
    ).copyWith(status: AuthStatus.unauthenticated);
    expect(state.errorMessage, isNull);
    expect(state.successMessage, isNull);
  });
}
