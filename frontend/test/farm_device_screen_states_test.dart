"""Screen-level smoke tests using only in-memory Riverpod providers.

Firebase, network, device hardware and pump actions are not involved.
"""
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:major_proj_1/core/storage/local_storage_service.dart';
import 'package:major_proj_1/features/auth/controllers/auth_controller.dart';
import 'package:major_proj_1/features/devices/screens/device_management_screen.dart';
import 'package:major_proj_1/features/farm/screens/farm_management_screen.dart';
import 'package:major_proj_1/models/device/device_model.dart';
import 'package:major_proj_1/models/farm/farm_model.dart';
import 'package:major_proj_1/repositories/farm/farm_repository.dart';
import 'package:major_proj_1/services/auth/auth_service.dart';
import 'package:major_proj_1/services/otp/otp_service.dart';

class _OfflineFarmRepository implements FarmRepository {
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
    String userId, String farmId, String plotId,
  ) => throw UnimplementedError();
}

void main() {
  Future<void> showScreen(
    WidgetTester tester, {
    required String path,
    required Future<List<FarmModel>> Function() getFarms,
    required Future<List<DeviceModel>> Function() getDevices,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final storage = await LocalStorageService.init();
    final router = GoRouter(
      initialLocation: path,
      routes: [
        GoRoute(
          path: '/farms',
          builder: (_, __) => const FarmManagementScreen(),
        ),
        GoRoute(
          path: '/devices',
          builder: (_, __) => const DeviceManagementScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWithValue(storage),
          authServiceProvider.overrideWithValue(IsolatedAuthService(storage)),
          farmRepositoryProvider.overrideWithValue(_OfflineFarmRepository()),
          otpServiceProvider.overrideWith((ref) => OtpService(storage.raw)),
          farmsProvider.overrideWith((ref) => getFarms()),
          devicesProvider.overrideWith((ref) => getDevices()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('farm management empty state explains how to begin', (tester) async {
    await showScreen(
      tester, path: '/farms',
      getFarms: () async => <FarmModel>[],
      getDevices: () async => <DeviceModel>[],
    );
    expect(find.text('Farm management'), findsOneWidget);
    expect(find.text('Start with your first farm'), findsOneWidget);
    expect(find.text('Add your first farm'), findsOneWidget);
  });

  testWidgets('farm management API failure offers retry', (tester) async {
    await showScreen(
      tester, path: '/farms',
      getFarms: () async => throw StateError('simulated farm error'),
      getDevices: () async => <DeviceModel>[],
    );
    expect(find.textContaining('Could not load your farms'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('farm management shows portfolio when farms are present', (tester) async {
    final farm = FarmModel(
      id: 'farm-test', userId: 'owner',
      name: 'North Areca Farm', location: 'Mysuru',
      sizeAcres: 2, waterSource: 'Borewell',
      irrigationMethod: 'Drip',
      createdAt: DateTime.utc(2026, 1, 1),
    );
    await showScreen(
      tester, path: '/farms',
      getFarms: () async => [farm],
      getDevices: () async => <DeviceModel>[],
    );
    expect(find.text('Your farm portfolio'), findsOneWidget);
    expect(find.text('North Areca Farm'), findsWidgets);
  });

  testWidgets('device management empty state does not fabricate sensor data',
      (tester) async {
    await showScreen(
      tester, path: '/devices',
      getFarms: () async => <FarmModel>[],
      getDevices: () async => <DeviceModel>[],
    );
    expect(find.text('Devices & sensors'), findsOneWidget);
    expect(find.text('No devices registered'), findsOneWidget);
    expect(find.textContaining('No sensor values are generated yet'),
        findsOneWidget);
    expect(find.text('Register device'), findsOneWidget);
  });

  testWidgets('device management API failure offers retry', (tester) async {
    await showScreen(
      tester, path: '/devices',
      getFarms: () async => <FarmModel>[],
      getDevices: () async => throw StateError('simulated devices error'),
    );
    expect(find.textContaining('Unable to load devices'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });
}
