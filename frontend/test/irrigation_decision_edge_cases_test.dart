import 'package:flutter_test/flutter_test.dart';
import 'package:major_proj_1/core/irrigation/irrigation_decision_engine.dart';
import 'package:major_proj_1/core/irrigation/irrigation_models.dart';
import 'package:major_proj_1/core/services/crop_growth_stage_service.dart';

void main() {
  const engine = IrrigationDecisionEngine();
  final now = DateTime.utc(2026, 12, 17, 10);

  IrrigationInput sample({
    double? moisture = 24,
    int ageDays = 2200,
    CropGrowthStage stage = CropGrowthStage.bearing,
    double? temperature = 34,
    double? humidity = 40,
    double? rainfall = 0,
    String weather = 'dry',
    double? forecastRain,
    double? forecastProbability,
    double? forecastEt0,
    RecentIrrigation recent = const RecentIrrigation(),
  }) => IrrigationInput(
    soilMoisture: moisture,
    cropAgeDays: ageDays,
    growthStage: stage,
    temperature: temperature,
    humidity: humidity,
    rainfall: rainfall,
    weatherContext: weather,
    forecastPrecipitation24h: forecastRain,
    forecastPrecipitationProbability24h: forecastProbability,
    forecastEt024h: forecastEt0,
    recentIrrigation: recent,
    observedAt: now,
  );

  IrrigationDecision decide(IrrigationInput input) => engine.decide(
    input: input,
    mode: IrrigationMode.recommendationOnly,
    now: now,
  );

  test('invalid sensor readings are blocked even under dry conditions', () {
    final bad = decide(sample(moisture: 101));
    expect(bad.irrigationRecommended, isFalse);
    expect(bad.suggestedDuration, Duration.zero);
    expect(bad.factors, contains('Invalid or out-of-range sensor input'));
  });

  test('negative crop age blocks recommendation', () {
    expect(decide(sample(ageDays: -1)).irrigationRecommended, isFalse);
  });

  test('very wet soil reduces irrigation demand', () {
    final wet = decide(sample(moisture: 95, temperature: 25, humidity: 80, weather: 'wet'));
    expect(wet.irrigationRecommended, isFalse);
    expect(wet.factors, contains('High soil moisture'));
  });

  test('heavy forecast rain suppresses irrigation and reports factors', () {
    final dry = decide(sample());
    final rainy = decide(sample(
      forecastRain: 12,
      forecastProbability: 85,
      weather: 'rain',
    ));
    expect(dry.irrigationRecommended, isTrue);
    expect(rainy.factors, contains('Meaningful rainfall is forecast in the next 24 hours'));
    expect(rainy.factors, contains('High probability of rain supports delaying irrigation'));
    expect(rainy.irrigationRecommended, isFalse);
  });

  test('evapotranspiration contributes to water-demand factors', () {
    final result = decide(sample(forecastEt0: 6));
    expect(result.factors, contains('High reference evapotranspiration increases water demand'));
  });

  test('recent watering cooldown applies even when soil is dry and hot', () {
    final recent = RecentIrrigation(
      startedAt: now.subtract(const Duration(hours: 11)),
      duration: const Duration(minutes: 10),
    );
    final result = decide(sample(
      moisture: 10, temperature: 40, forecastEt0: 6, recent: recent,
    ));
    expect(result.irrigationRecommended, isFalse);
    expect(result.suggestedDuration, Duration.zero);
  });

  test('watering at 12 hours is outside hard cooldown', () {
    final recent = RecentIrrigation(
      startedAt: now.subtract(const Duration(hours: 12)),
      duration: const Duration(minutes: 10),
    );
    final result = decide(sample(
      moisture: 10, temperature: 40, forecastEt0: 6, recent: recent,
    ));
    expect(result.irrigationRecommended, isTrue);
  });

  test('decision timestamp and summary serialize deterministically', () {
    final decision = decide(sample());
    final json = decision.toMap();
    expect(json['mode'], 'recommendationOnly');
    expect(json['irrigationRecommended'], isTrue);
    expect(json['createdAt'], now.toIso8601String());
    expect(json['factors'], isNotEmpty);
    expect(json['suggestedDurationSeconds'], greaterThan(0));
    expect(decision.suggestedDuration, lessThanOrEqualTo(const Duration(minutes: 30)));
  });

  test('decision factors cannot be modified after calculation', () {
    final decision = decide(sample());
    expect(() => decision.factors.add('changed'), throwsUnsupportedError);
  });

  test('mode labels are clear and distinct', () {
    expect(IrrigationMode.recommendationOnly.label, 'Recommendation only');
    expect(IrrigationMode.automatic.label, 'Automatic');
    expect(IrrigationMode.manual.label, 'Manual');
  });
}
