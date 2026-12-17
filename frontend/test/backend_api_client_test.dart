import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:major_proj_1/services/backend/backend_api.dart';

void main() {
  test('health reads structured success response', () async {
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/health');
        return http.Response('{"status":"ok","ml":"ready"}', 200);
      }),
    );
    final result = await api.health();
    expect(result['status'], 'ok');
    expect(result['ml'], 'ready');
  });

  test('weather place query encodes administrative fields', () async {
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((request) async {
        expect(request.url.path, '/api/v1/weather');
        expect(request.url.queryParameters['district'], 'Mysuru');
        expect(request.url.queryParameters['village'], 'Halli Village');
        expect(request.url.queryParameters['taluk'], 'Nanjangud');
        return http.Response(jsonEncode({
          'location': {
            'name': 'Halli Village', 'latitude': 12.3, 'longitude': 76.6,
          },
          'current': {'temperature': 29},
        }), 200);
      }),
    );
    final weather = await api.getWeatherByPlace(
      district: 'Mysuru', taluk: 'Nanjangud', village: 'Halli Village',
    );
    expect(weather.locationName, 'Halli Village');
    expect(weather.temperature, 29);
  });

  test('weather coordinates query sends GPS and supplied label', () async {
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((request) async {
        expect(request.url.queryParameters['lat'], '12.2958');
        expect(request.url.queryParameters['lon'], '76.6394');
        expect(request.url.queryParameters['location'], 'My Farm');
        return http.Response('{"location":{"name":"My Farm"}}', 200);
      }),
    );
    final weather = await api.getWeatherByCoordinates(
      latitude: 12.2958, longitude: 76.6394, label: 'My Farm',
    );
    expect(weather.locationName, 'My Farm');
  });

  test('prediction request serializes submitted features', () async {
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/api/v1/predict');
        expect(request.headers['content-type'], contains('application/json'));
        expect(jsonDecode(request.body)['features']['moisture'], 20);
        return http.Response('{"received_features":{"moisture":20}}', 200);
      }),
    );
    final result = await api.predict({'moisture': 20});
    expect(result['received_features']['moisture'], 20);
  });

  test('non-2xx status becomes typed backend exception', () async {
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((_) async =>
          http.Response('{"detail":"Upstream unavailable"}', 502)),
    );
    await expectLater(
      api.health(),
      throwsA(isA<BackendApiException>()
          .having((e) => e.statusCode, 'statusCode', 502)
          .having((e) => e.message, 'message', 'Upstream unavailable')),
    );
  });

  test('non-JSON error response preserves status and readable detail', () async {
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((_) async => http.Response('Bad Gateway', 502)),
    );
    await expectLater(
      api.health(),
      throwsA(isA<BackendApiException>()
          .having((e) => e.statusCode, 'statusCode', 502)
          .having((e) => e.message, 'message', 'Bad Gateway')),
    );
  });

  test('empty image fails locally without HTTP request', () async {
    var called = false;
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }),
    );
    await expectLater(
      api.predictImage(Uint8List(0)),
      throwsA(isA<BackendApiException>()
          .having((e) => e.statusCode, 'statusCode', 400)),
    );
    expect(called, isFalse);
  });

  test('oversized image fails locally before multipart upload', () async {
    var called = false;
    final api = BackendApi(
      baseUrl: 'http://localhost:8000',
      client: MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }),
    );
    await expectLater(
      api.predictImage(Uint8List(10 * 1024 * 1024 + 1)),
      throwsA(isA<BackendApiException>()
          .having((e) => e.statusCode, 'statusCode', 413)),
    );
    expect(called, isFalse);
  });

  test('backend exception includes HTTP status in string representation', () {
    const error = BackendApiException(401, 'Unauthorized');
    expect(error.toString(), contains('401'));
    expect(error.toString(), contains('Unauthorized'));
  });
}
