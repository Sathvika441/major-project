// Weather screen tests without GPS, Firebase, or network traffic.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:major_proj_1/core/services/device_location_service.dart';
import 'package:major_proj_1/core/storage/local_storage_service.dart';
import 'package:major_proj_1/features/auth/controllers/auth_controller.dart';
import 'package:major_proj_1/features/weather/screens/weather_screen.dart';
import 'package:major_proj_1/models/farm/farm_model.dart';
import 'package:major_proj_1/models/weather/weather_model.dart';
import 'package:major_proj_1/repositories/farm/farm_repository.dart';
import 'package:major_proj_1/services/auth/auth_service.dart';
import 'package:major_proj_1/services/backend/backend_api.dart';
import 'package:major_proj_1/services/otp/otp_service.dart';

class _LocationOffline extends DeviceLocationService {
  @override
  Future<DeviceLocation?> resolveCurrentLocation({bool forceRefresh = false}) async => null;

  @override
  Future<Map<String, String>?> loadLastWeatherPlace() async => null;
}

class _WeatherApi extends BackendApi {
  _WeatherApi({this.fail = false});
  final bool fail;
  String? requestedDistrict;

  @override
  Future<WeatherData> getWeatherByPlace({
    String state = 'Karnataka',
    String district = '',
    String taluk = '',
    String village = '',
    String location = '',
  }) async {
    requestedDistrict = district;
    if (fail) throw const BackendApiException(502, 'Forecast provider unavailable');
    return WeatherData.fromMap({
      'location': {
        'name': 'Shivamogga', 'latitude': 13.93, 'longitude': 75.56,
        'resolved_level': 'district',
      },
      'current': {'temperature': 27, 'weather_code': 1},
      'next_24h': {'precipitation_mm': 2},
      'daily': [],
      'hourly': [],
      'guidance': {
        'spraying': 'Suitable', 'drying': 'Suitable',
        'transport': 'Suitable', 'irrigation': 'Check soil',
        'status_line': 'Weather suitable for field work',
      },
    });
  }
}

class _NoFarmRepository implements FarmRepository {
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
  Future<void> showWeather(WidgetTester tester, _WeatherApi api) async {
    SharedPreferences.setMockInitialValues({});
    final storage = await LocalStorageService.init();
    final router = GoRouter(
      initialLocation: '/weather',
      routes: [
        GoRoute(path: '/weather', builder: (_, __) => const WeatherScreen()),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStorageServiceProvider.overrideWithValue(storage),
          authServiceProvider.overrideWithValue(IsolatedAuthService(storage)),
          farmRepositoryProvider.overrideWithValue(_NoFarmRepository()),
          otpServiceProvider.overrideWith((ref) => OtpService(storage.raw)),
          deviceLocationServiceProvider.overrideWithValue(_LocationOffline()),
          backendApiProvider.overrideWithValue(api),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump();
    // Let location lookup, weather API and SharedPreferences cache settle.
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  }

  testWidgets('weather screen loads local forecast when GPS is unavailable',
      (tester) async {
    final api = _WeatherApi();
    await showWeather(tester, api);
    expect(api.requestedDistrict, 'Shivamogga');
    expect(find.text('Weather'), findsOneWidget);
    expect(find.text("Today's farm guidance"), findsOneWidget);
    expect(find.byType(WeatherScreen), findsOneWidget);
  });

  testWidgets('weather screen offers location fallback when provider fails',
      (tester) async {
    await showWeather(tester, _WeatherApi(fail: true));
    expect(find.textContaining('Forecast provider unavailable'), findsOneWidget);
    expect(find.text('Choose Karnataka location'), findsOneWidget);
  });
}
