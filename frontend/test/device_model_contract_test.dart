import 'package:flutter_test/flutter_test.dart';
import 'package:major_proj_1/models/device/device_model.dart';

void main() {
  final timestamp = DateTime.utc(2026, 12, 17, 10);

  SensorReading reading({double? soilMoisture = 40}) => SensorReading(
    soilMoisture: soilMoisture,
    temperature: 29,
    humidity: 60,
    rainfall: 2,
    timestamp: timestamp,
  );

  DeviceModel device({
    DateTime? lastSeen,
    bool isActive = true,
    SensorReading? latestReading,
  }) => DeviceModel(
    id: 'record-1',
    userId: 'owner-1',
    farmId: 'farm-1',
    plotId: 'plot-1',
    deviceId: 'esp32-1',
    name: 'Soil sensor',
    lastSeen: lastSeen ?? DateTime.now(),
    latestReading: latestReading,
    isActive: isActive,
  );

  test('sensor reading serialization preserves decimal values and timestamp', () {
    final restored = SensorReading.fromMap(reading().toMap());
    expect(restored.soilMoisture, 40);
    expect(restored.temperature, 29);
    expect(restored.humidity, 60);
    expect(restored.rainfall, 2);
    expect(restored.timestamp, timestamp);
    expect(restored.isValid, isTrue);
  });

  test('sensor moisture boundaries are inclusive', () {
    expect(reading(soilMoisture: 0).isValid, isTrue);
    expect(reading(soilMoisture: 100).isValid, isTrue);
    expect(reading(soilMoisture: -1).isValid, isFalse);
    expect(reading(soilMoisture: 101).isValid, isFalse);
  });

  test('sensor missing optional values does not imply invalid reading', () {
    final raw = SensorReading(timestamp: timestamp);
    expect(raw.isValid, isTrue);
    expect(raw.soilMoisture, isNull);
  });

  test('device model serializes owned farm and latest reading', () {
    final original = device(latestReading: reading());
    final restored = DeviceModel.fromMap(original.toMap());
    expect(restored.id, 'record-1');
    expect(restored.userId, 'owner-1');
    expect(restored.farmId, 'farm-1');
    expect(restored.plotId, 'plot-1');
    expect(restored.latestReading?.soilMoisture, 40);
    expect(restored.isActive, isTrue);
  });

  test('device copyWith edits metadata while preserving physical device ID', () {
    final changed = device(latestReading: reading()).copyWith(
      name: 'Updated sensor',
      farmId: 'farm-2',
      isActive: false,
    );
    expect(changed.name, 'Updated sensor');
    expect(changed.farmId, 'farm-2');
    expect(changed.isActive, isFalse);
    expect(changed.deviceId, 'esp32-1');
    expect(changed.userId, 'owner-1');
  });

  test('device without reading reports unknown state', () {
    expect(device().connectionState, DeviceConnectionState.unknown);
    expect(device(isActive: false, latestReading: reading()).connectionState,
        DeviceConnectionState.unknown);
  });

  test('device recent reading is online', () {
    final result = device(
      lastSeen: DateTime.now().subtract(const Duration(minutes: 2)),
      latestReading: reading(),
    );
    expect(result.connectionState, DeviceConnectionState.online);
  });

  test('device becomes stale when last seen more than five minutes ago', () {
    final result = device(
      lastSeen: DateTime.now().subtract(const Duration(minutes: 12)),
      latestReading: reading(),
    );
    expect(result.connectionState, DeviceConnectionState.stale);
  });

  test('device becomes offline after one hour', () {
    final result = device(
      lastSeen: DateTime.now().subtract(const Duration(hours: 2)),
      latestReading: reading(),
    );
    expect(result.connectionState, DeviceConnectionState.offline);
  });
}
