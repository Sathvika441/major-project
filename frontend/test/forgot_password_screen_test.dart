import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:major_proj_1/core/storage/local_storage_service.dart';
import 'package:major_proj_1/features/auth/controllers/auth_controller.dart';
import 'package:major_proj_1/features/auth/screens/forgot_password_screen.dart';
import 'package:major_proj_1/models/farm/farm_model.dart';
import 'package:major_proj_1/models/user/user_model.dart';
import 'package:major_proj_1/repositories/farm/farm_repository.dart';
import 'package:major_proj_1/services/auth/auth_service.dart';
import 'package:major_proj_1/services/otp/otp_service.dart';

class _ResetAuthService implements AuthService {
  String? requestedEmail;

  @override
  Future<void> sendPasswordResetEmail(String email) async {
    requestedEmail = email;
  }

  @override
  Future<UserModel?> getCurrentUser() async => null;

  @override
  Future<UserModel> login({required String email, required String password}) =>
      throw UnimplementedError();

  @override
  Future<UserModel> signUp({
    required String name,
    required String email,
    required String phone,
    required String password,
  }) => throw UnimplementedError();

  @override
  Future<UserModel> signInWithGoogle() => throw UnimplementedError();

  @override
  Future<void> updateCurrentUser(UserModel user) async {}

  @override
  Future<void> sendEmailVerification() async {}

  @override
  Future<void> logout() async {}
}

class _NoFarms implements FarmRepository {
  @override
  Future<List<FarmModel>> getFarms(String userId) async => [];

  @override
  Stream<List<FarmModel>> watchFarms(String userId) => const Stream.empty();

  @override
  Future<FarmModel> saveFarm(FarmModel farm) => throw UnimplementedError();

  @override
  Future<void> deactivateFarm(String userId, String farmId) =>
      throw UnimplementedError();

  @override
  Future<List<PlotModel>> getPlots(String userId, String farmId) async => [];

  @override
  Future<PlotModel> savePlot(String userId, PlotModel plot) =>
      throw UnimplementedError();

  @override
  Future<void> deactivatePlot(
    String userId,
    String farmId,
    String plotId,
  ) => throw UnimplementedError();
}

void main() {
  Future<_ResetAuthService> pumpResetScreen(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = await LocalStorageService.init();
    final auth = _ResetAuthService();
    final router = GoRouter(
      initialLocation: '/forgot-password',
      routes: [
        GoRoute(
          path: '/forgot-password',
          builder: (context, state) => const ForgotPasswordScreen(),
        ),
        GoRoute(
          path: '/login',
          builder: (context, state) => const Text('Sign in destination'),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(ProviderScope(
      overrides: [
        localStorageServiceProvider.overrideWithValue(storage),
        authServiceProvider.overrideWithValue(auth),
        farmRepositoryProvider.overrideWithValue(_NoFarms()),
        otpServiceProvider.overrideWith((ref) => OtpService(storage.raw)),
      ],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pump();
    return auth;
  }

  testWidgets('password reset form displays relevant fields and instructions',
      (tester) async {
    await pumpResetScreen(tester);
    expect(find.text('Reset your password'), findsOneWidget);
    expect(find.text('Registered email'), findsOneWidget);
    expect(find.text('Send reset link'), findsOneWidget);
    expect(find.text('Back to sign in'), findsOneWidget);
  });

  testWidgets('invalid email is blocked before a reset request',
      (tester) async {
    final auth = await pumpResetScreen(tester);
    await tester.enterText(find.byType(TextFormField), 'not-an-email');
    await tester.tap(find.text('Send reset link'));
    await tester.pump();
    expect(auth.requestedEmail, isNull);
    expect(find.byType(Form), findsOneWidget);
  });

  testWidgets('valid email sends reset request and shows success feedback',
      (tester) async {
    final auth = await pumpResetScreen(tester);
    await tester.enterText(find.byType(TextFormField), 'farmer@example.com');
    await tester.tap(find.text('Send reset link'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(auth.requestedEmail, 'farmer@example.com');
    expect(find.textContaining('Password reset link sent'), findsOneWidget);
  });

  testWidgets('back to sign in navigates to login', (tester) async {
    await pumpResetScreen(tester);
    await tester.tap(find.text('Back to sign in'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Sign in destination'), findsOneWidget);
  });
}
