import 'package:flutter_test/flutter_test.dart';
import 'package:major_proj_1/services/sensors/simulated_sensor_service.dart';

void main() {
  test('simulated moisture stays within implementation bounds', () {
    final service = SimulatedSensorService();
    for (var i = 0; i < 100; i++) {
      final reading = service.generateReading();
      expect(reading.soilMoisture, inInclusiveRange(15, 70));
      expect(reading.isValid, isTrue);
    }
  });

  test('simulated readings keep temperatures and humidity within ranges', () {
    final service = SimulatedSensorService();
    for (var i = 0; i < 100; i++) {
      final reading = service.generateReading();
      expect(reading.temperature, inInclusiveRange(24, 38));
      expect(reading.humidity, inInclusiveRange(45, 85));
      expect(reading.rainfall, inInclusiveRange(0, 8));
    }
  });

  test('simulated sensor timestamp is close to creation time', () {
    final before = DateTime.now();
    final reading = SimulatedSensorService().generateReading();
    final after = DateTime.now();
    expect(reading.timestamp.isBefore(before), isFalse);
    expect(reading.timestamp.isAfter(after), isFalse);
  });
}
