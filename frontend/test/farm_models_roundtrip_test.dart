import 'package:flutter_test/flutter_test.dart';
import 'package:major_proj_1/models/farm/farm_model.dart';
import 'package:major_proj_1/models/farm/farm_profile_model.dart';

void main() {
  final planted = DateTime(2020, 1, 1);
  final created = DateTime.utc(2026, 1, 1);

  FarmModel farm() => FarmModel(
    id: 'farm-1',
    userId: 'owner-1',
    name: 'Areca Farm',
    location: 'Mysuru',
    sizeAcres: 2.5,
    waterSource: 'Borewell',
    irrigationMethod: 'Drip',
    createdAt: created,
    plantingDate: planted,
    district: 'Mysuru',
    plantingDateHistory: [
      {'date': '2020-01-01', 'note': 'original'},
    ],
  );

  FarmProfileModel profile() => FarmProfileModel(
    userId: 'owner-1',
    name: 'Farmer',
    phone: '9000000000',
    location: 'Mysuru',
    language: 'English',
    notificationsEnabled: true,
    farmName: 'Areca Farm',
    farmSizeAcres: 2.5,
    waterSource: 'Borewell',
    irrigationMethod: 'Drip',
    crop: 'Arecanut',
    plantingDate: planted,
    district: 'Mysuru',
  );

  test('farm model serializes planting and ownership details', () {
    final original = farm();
    final restored = FarmModel.fromMap(original.toMap());
    expect(restored.id, original.id);
    expect(restored.userId, original.userId);
    expect(restored.sizeAcres, 2.5);
    expect(restored.plantingDate, planted);
    expect(restored.plantingDateHistory.single['note'], 'original');
    expect(restored.district, 'Mysuru');
    expect(restored.isActive, isTrue);
    expect(restored.cropAgeDays, greaterThan(0));
    expect(restored.growthStageLabel, isNotEmpty);
  });

  test('farm copyWith changes editable fields without changing ownership', () {
    final changed = farm().copyWith(
      name: 'Updated Farm', sizeAcres: 3.5, isActive: false,
      irrigationMethod: 'Sprinkler',
    );
    expect(changed.name, 'Updated Farm');
    expect(changed.sizeAcres, 3.5);
    expect(changed.isActive, isFalse);
    expect(changed.irrigationMethod, 'Sprinkler');
    expect(changed.id, 'farm-1');
    expect(changed.userId, 'owner-1');
  });

  test('farm map accepts defaults and optional planting date', () {
    final restored = FarmModel.fromMap({
      'id': 'farm-2', 'userId': 'owner-1',
      'name': 'Another Farm', 'location': 'Karnataka',
      'createdAt': created.toIso8601String(),
    });
    expect(restored.plantingDate, isNull);
    expect(restored.cropAgeDays, isNull);
    expect(restored.growthStage, isNull);
    expect(restored.sizeAcres, 0);
    expect(restored.waterSource, 'Borewell');
    expect(restored.isActive, isTrue);
  });

  test('plot serializes metadata and preserves farm association', () {
    final plot = PlotModel(
      id: 'plot-1', farmId: 'farm-1', name: 'North Plot',
      areaAcres: 1.2, soilType: 'Loam', plantingDate: planted,
      cropMetadata: const {'palmCount': 100}, deviceId: 'esp32-1',
    );
    final restored = PlotModel.fromMap(plot.toMap());
    expect(restored.id, 'plot-1');
    expect(restored.farmId, 'farm-1');
    expect(restored.areaAcres, 1.2);
    expect(restored.cropMetadata['palmCount'], 100);
    expect(restored.deviceId, 'esp32-1');
    expect(restored.growthStage, isNotEmpty);
    final changed = restored.copyWith(name: 'East Plot', isActive: false);
    expect(changed.name, 'East Plot');
    expect(changed.isActive, isFalse);
    expect(changed.farmId, 'farm-1');
  });

  test('farm profile map and JSON roundtrip preserve values', () {
    final original = profile();
    final restored = FarmProfileModel.fromJson(original.toJson());
    expect(restored.userId, original.userId);
    expect(restored.farmSizeAcres, 2.5);
    expect(restored.plantingDate, planted);
    expect(restored.district, 'Mysuru');
    expect(restored.notificationsEnabled, isTrue);
    expect(restored.cropAgeDays, greaterThan(0));
  });

  test('farm profile constructs location from administrative divisions', () {
    final raw = profile().toMap()
      ..['location'] = ''
      ..['village'] = 'Village'
      ..['taluk'] = 'Taluk';
    final restored = FarmProfileModel.fromMap(raw);
    expect(restored.location, 'Village, Taluk, Mysuru, Karnataka');
  });

  test('farm profile copyWith changes preferences and keeps stable user ID', () {
    final changed = profile().copyWith(
      name: 'Updated Farmer', notificationsEnabled: false,
      waterSource: 'Canal', farmSizeAcres: 5,
    );
    expect(changed.name, 'Updated Farmer');
    expect(changed.notificationsEnabled, isFalse);
    expect(changed.waterSource, 'Canal');
    expect(changed.farmSizeAcres, 5);
    expect(changed.userId, 'owner-1');
  });

  test('farm profile defaults optional fields from sparse map', () {
    final minimal = FarmProfileModel.fromMap({
      'userId': 'owner-1', 'name': 'Farmer',
    });
    expect(minimal.state, 'Karnataka');
    expect(minimal.crop, 'Arecanut');
    expect(minimal.irrigationMethod, 'Drip');
    expect(minimal.notificationsEnabled, isTrue);
    expect(minimal.landSurveyNumber, isEmpty);
  });
}
