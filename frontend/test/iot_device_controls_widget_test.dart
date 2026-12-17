// Offline widget tests for irrigation controls; all backend calls are stubbed.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:major_proj_1/features/devices/widgets/iot_device_controls.dart';
import 'package:major_proj_1/services/backend/backend_api.dart';

class _FakeIoTApi extends BackendApi {
  _FakeIoTApi({this.failToLoad = false, this.stopActive = false});
  final bool failToLoad;
  bool stopActive;
  int stopCalls = 0;
  int controlCalls = 0;
  String? lastMode;
  bool? lastPumpRequest;

  @override
  Future<Map<String, dynamic>> getIoTStatus(String deviceId) async {
    if (failToLoad) {
      throw const BackendApiException(503, 'IoT service unavailable');
    }
    return {
      'command': {
        'mode': 'manual', 'pump_on': false,
        'emergency_stop': stopActive, 'reason': 'Safety checks active',
      },
      'latest_reading': {'soil_moisture_percent': 42},
    };
  }

  @override
  Future<Map<String, dynamic>> setIoTControl(
    String deviceId, {String? mode, bool? pumpOn}
  ) async {
    controlCalls++;
    lastMode = mode;
    lastPumpRequest = pumpOn;
    return {};
  }

  @override
  Future<Map<String, dynamic>> setIoTEmergencyStop(
    String deviceId, {required bool active}
  ) async {
    stopCalls++;
    stopActive = active;
    return {};
  }

  @override
  Future<Map<String, dynamic>> getIoTReadings(
    String deviceId, {int limit = 50}
  ) async => {
    'readings': <Map<String, dynamic>>[],
  };
}

void main() {
  Future<void> showControls(WidgetTester tester, _FakeIoTApi api) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [backendApiProvider.overrideWithValue(api)],
        child: const MaterialApp(
          home: Scaffold(body: SingleChildScrollView(
            child: IoTDeviceControls(deviceId: 'device-test'),
          )),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('IoT controls show pump OFF and latest sensor reading',
      (tester) async {
    await showControls(tester, _FakeIoTApi());
    // Both the current-status chip and the OFF action use this label.
    expect(find.text('Pump OFF'), findsWidgets);
    expect(find.text('Moisture: 42.0%'), findsOneWidget);
    expect(find.text('Emergency stop clear'), findsOneWidget);
  });

  testWidgets('IoT backend error displays clear failure message',
      (tester) async {
    await showControls(tester, _FakeIoTApi(failToLoad: true));
    expect(find.text('IoT service unavailable'), findsOneWidget);
  });

  testWidgets('active emergency stop prevents pump-on request',
      (tester) async {
    final api = _FakeIoTApi(stopActive: true);
    await showControls(tester, api);
    expect(find.text('Emergency stop ACTIVE'), findsOneWidget);
    final onButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Request pump ON'),
    );
    expect(onButton.onPressed, isNull);
    expect(api.controlCalls, 0);
    expect(find.text('Clear stop'), findsOneWidget);
  });

  testWidgets('emergency stop request reaches backend client',
      (tester) async {
    final api = _FakeIoTApi();
    await showControls(tester, api);
    await tester.ensureVisible(find.text('Emergency stop'));
    await tester.tap(find.text('Emergency stop'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.stopCalls, 1);
    expect(api.stopActive, isTrue);
    expect(find.text('Emergency stop ACTIVE'), findsOneWidget);
  });

  testWidgets('manual OFF sends an explicit OFF command', (tester) async {
    final api = _FakeIoTApi();
    await showControls(tester, api);
    await tester.ensureVisible(find.text('Manual mode / OFF'));
    await tester.tap(find.text('Manual mode / OFF'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(api.controlCalls, 1);
    expect(api.lastMode, 'manual');
    expect(api.lastPumpRequest, isFalse);
  });

  testWidgets('history shows empty state when no readings are saved',
      (tester) async {
    await showControls(tester, _FakeIoTApi());
    await tester.ensureVisible(find.text('History'));
    await tester.tap(find.text('History'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Sensor history'), findsOneWidget);
    expect(find.text('No persisted readings yet.'), findsOneWidget);
  });
}
