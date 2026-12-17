import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:major_proj_1/app/theme/theme_mode_controller.dart';
import 'package:major_proj_1/core/storage/local_storage_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('theme defaults to dark mode when nothing is saved', () async {
    final storage = await LocalStorageService.init();
    final controller = ThemeModeController(storage);
    addTearDown(controller.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(controller.debugState, ThemeMode.dark);
  });

  test('theme restores previously selected light mode', () async {
    SharedPreferences.setMockInitialValues({
      LocalStorageKeys.themeMode: ThemeMode.light.name,
    });
    final storage = await LocalStorageService.init();
    final controller = ThemeModeController(storage);
    addTearDown(controller.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(controller.debugState, ThemeMode.light);
  });

  test('theme toggles and persists choice across new controller', () async {
    final storage = await LocalStorageService.init();
    final controller = ThemeModeController(storage);
    addTearDown(controller.dispose);
    await controller.toggle();
    expect(controller.debugState, ThemeMode.light);
    expect(storage.raw.getString(LocalStorageKeys.themeMode), 'light');
    final restored = ThemeModeController(storage);
    addTearDown(restored.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(restored.debugState, ThemeMode.light);
  });
}
