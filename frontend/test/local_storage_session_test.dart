import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:major_proj_1/core/storage/local_storage_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('new storage starts signed out with onboarding incomplete', () async {
    final storage = await LocalStorageService.init();
    expect(storage.isAuthenticated(), isFalse);
    expect(storage.getSessionUserId(), isNull);
    expect(storage.isOtpVerified(), isFalse);
    expect(storage.hasCompletedOnboarding(), isFalse);
    expect(storage.hasCompletedPhaseA(), isFalse);
    expect(storage.hasCompletedPhaseB(), isFalse);
  });

  test('save session retains user ID and serialized profile', () async {
    final storage = await LocalStorageService.init();
    await storage.saveSession('user-1', '{"uid":"user-1"}');
    expect(storage.isAuthenticated(), isTrue);
    expect(storage.getSessionUserId(), 'user-1');
    expect(storage.getSessionUserJson(), '{"uid":"user-1"}');
  });

  test('clear session removes credentials and signs out', () async {
    final storage = await LocalStorageService.init();
    await storage.saveSession('user-1', '{"uid":"user-1"}');
    await storage.clearSession();
    expect(storage.isAuthenticated(), isFalse);
    expect(storage.getSessionUserId(), isNull);
    expect(storage.getSessionUserJson(), isNull);
  });

  test('remembered email can be saved then cleared', () async {
    final storage = await LocalStorageService.init();
    await storage.setRememberedEmail('farmer@example.com');
    expect(storage.getRememberedEmail(), 'farmer@example.com');
    await storage.clearRememberedEmail();
    expect(storage.getRememberedEmail(), isNull);
  });

  test('OTP and requested permission flags persist', () async {
    final storage = await LocalStorageService.init();
    await storage.setOtpVerified(true);
    await storage.setHasRequestedPermissions(true);
    expect(storage.isOtpVerified(), isTrue);
    expect(storage.hasRequestedPermissions(), isTrue);
  });

  test('onboarding phase and migration flags persist', () async {
    final storage = await LocalStorageService.init();
    await storage.setOnboardingRequired(true);
    await storage.setCompletedPhaseA(true);
    await storage.setCompletedPhaseB(true);
    await storage.setPhaseBMigrated(true);
    await storage.setOnboardingCompleted(true);
    expect(storage.isOnboardingRequired(), isTrue);
    expect(storage.hasCompletedPhaseA(), isTrue);
    expect(storage.hasCompletedPhaseB(), isTrue);
    expect(storage.hasPhaseBMigrated(), isTrue);
    expect(storage.hasCompletedOnboarding(), isTrue);
  });
}
