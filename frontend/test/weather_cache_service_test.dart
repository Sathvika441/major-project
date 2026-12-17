import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:major_proj_1/services/backend/weather_cache_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('weather cache returns null before data has been saved', () async {
    final cache = WeatherCacheService();
    expect(await cache.load(), isNull);
  });

  test('weather cache saves and restores nested forecasts', () async {
    final cache = WeatherCacheService();
    await cache.save({
      'location': {'name': 'Mysuru'},
      'hourly': [
        {'temperature': 29, 'precipitation_mm': 2.5},
      ],
    });
    final restored = await cache.load();
    expect((restored!['location'] as Map)['name'], 'Mysuru');
    expect((restored['hourly'] as List).single['precipitation_mm'], 2.5);
  });

  test('weather cache ignores invalid JSON without crashing', () async {
    SharedPreferences.setMockInitialValues({
      'arecasmart_weather_cache_v2': '{not-valid-json',
    });
    expect(await WeatherCacheService().load(), isNull);
  });

  test('weather cache ignores valid JSON of wrong top-level type', () async {
    SharedPreferences.setMockInitialValues({
      'arecasmart_weather_cache_v2': '["not-an-object"]',
    });
    expect(await WeatherCacheService().load(), isNull);
  });
}
