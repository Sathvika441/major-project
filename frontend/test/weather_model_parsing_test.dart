import 'package:flutter_test/flutter_test.dart';
import 'package:major_proj_1/models/weather/weather_model.dart';

void main() {
  test('weather response parses location, current conditions, forecasts and guidance', () {
    final model = WeatherData.fromMap({
      'source': 'Open-Meteo',
      'location': {
        'name': 'Mysuru', 'resolved_level': 'coordinates',
        'timezone': 'Asia/Kolkata', 'latitude': 12.2958,
        'longitude': 76.6394,
      },
      'place': {'district': 'Mysuru', 'locality': 'Village'},
      'current': {
        'temperature': 28, 'humidity': 77.5, 'wind_kmh': 12,
        'precipitation_mm': 1.5, 'rain_mm': 1.5, 'weather_code': 61,
      },
      'next_24h': {
        'precipitation_mm': 7, 'precipitation_probability_max': 80,
        'et0_mm': 4.5,
      },
      'fetched_at': '2026-12-17T10:00:00Z',
      'updated_at': '2026-12-17T10:01:00Z',
      'hourly': [
        {'time': '2026-12-17T10:00', 'temperature': 28,
          'precipitation_probability': 80, 'precipitation_mm': 1.5,
          'weather_code': 61},
      ],
      'daily': [
        {'date': '2026-12-17', 'temperature_max': 32, 'temperature_min': 23,
          'precipitation_mm': 7, 'precipitation_probability': 80,
          'et0_mm': 4.5, 'weather_code': 61},
      ],
      'guidance': {
        'spraying': 'Avoid', 'drying': 'Caution',
        'transport': 'Suitable', 'irrigation': 'Not required',
        'status_line': 'Rain expected',
      },
    });
    expect(model.locationName, 'Mysuru');
    expect(model.latitude, closeTo(12.2958, 0.00001));
    expect(model.district, 'Mysuru');
    expect(model.temperature, 28);
    expect(model.rainMm, 1.5);
    expect(model.next24hEt0Mm, 4.5);
    expect(model.hourly.single.precipitationProbability, 80);
    expect(model.forecast.single.temperatureMax, 32);
    expect(model.guidance.irrigation, 'Not required');
    expect(model.weatherDescription, 'Rain');
    expect(model.fetchedAt.toUtc(), DateTime.utc(2026, 12, 17, 10));
  });

  test('sparse weather response applies safe display defaults', () {
    final model = WeatherData.fromMap({});
    expect(model.locationName, 'Current location');
    expect(model.source, 'Open-Meteo');
    expect(model.latitude, 0);
    expect(model.longitude, 0);
    expect(model.temperature, isNull);
    expect(model.next24hPrecipitationMm, 0);
    expect(model.next24hPrecipitationProbability, 0);
    expect(model.hourly, isEmpty);
    expect(model.forecast, isEmpty);
    expect(model.guidance.spraying, 'Caution');
    expect(model.guidance.irrigation, 'Check soil');
    expect(model.weatherDescription, 'Weather data');
  });

  test('legacy forecast field is supported and non-map records ignored', () {
    final model = WeatherData.fromMap({
      'forecast': [
        {'date': '2026-12-17', 'temperature_max': 30},
        'invalid row',
      ],
      'hourly': ['invalid row', {'time': 'now'}],
    });
    expect(model.forecast, hasLength(1));
    expect(model.forecast.single.temperatureMax, 30);
    expect(model.hourly, hasLength(1));
    expect(model.hourly.single.time, 'now');
  });

  test('missing numeric observations stay null rather than pretending to be zero', () {
    final hour = WeatherHour.fromMap({'time': 'now'});
    final day = WeatherDay.fromMap({'date': 'today'});
    expect(hour.temperature, isNull);
    expect(hour.precipitationMm, isNull);
    expect(day.et0Mm, isNull);
    expect(day.weatherCode, isNull);
  });

  test('weather code descriptions cover common conditions and unknown values', () {
    final cases = <int?, String>{
      0: 'Clear Sky', 1: 'Mainly Clear', 2: 'Partly Cloudy',
      3: 'Cloudy', 45: 'Fog', 53: 'Drizzle',
      56: 'Freezing Drizzle', 63: 'Rain', 66: 'Freezing Rain',
      71: 'Snow', 77: 'Snow Grains', 80: 'Rain Showers',
      85: 'Snow Showers', 95: 'Thunderstorm',
      99: 'Thunderstorm', 999: 'Weather data', null: 'Weather data',
    };
    for (final item in cases.entries) {
      expect(weatherDescriptionForCode(item.key), item.value);
    }
  });

  test('guidance defaults missing fields but preserves provided values', () {
    final guidance = WeatherGuidance.fromMap({
      'spraying': 'Avoid',
      'status_line': 'Thunderstorm risk',
    });
    expect(guidance.spraying, 'Avoid');
    expect(guidance.drying, 'Caution');
    expect(guidance.transport, 'Caution');
    expect(guidance.statusLine, 'Thunderstorm risk');
  });
}
