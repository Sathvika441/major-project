import 'dart:math' as math;

import '../services/crop_growth_stage_service.dart';
import 'irrigation_models.dart';

class IrrigationDecisionEngine {
  const IrrigationDecisionEngine();

  IrrigationDecision decide({
    required IrrigationInput input,
    required IrrigationMode mode,
    DateTime? now,
  }) {
    final createdAt = now ?? DateTime.now();
    final decisionId =
        'decision_' + createdAt.microsecondsSinceEpoch.toString();

    if (!input.isValid) {
      return IrrigationDecision(
        decisionId: decisionId,
        mode: mode,
        irrigationRecommended: false,
        confidence: 1,
        reason: 'Input validation failed; irrigation was blocked for safety.',
        suggestedDuration: Duration.zero,
        factors: const ['Invalid or out-of-range sensor input'],
        createdAt: createdAt,
      );
    }

    final factors = <String>[];
    final weights = <String, double>{};
    void addFactor(String reason, double weight) {
      factors.add(reason);
      weights[reason] = weight;
    }
    var score = 0.0;
    final moisture = input.soilMoisture;
    if (moisture == null) {
      factors.add('Soil moisture is unavailable');
    } else if (moisture < 20) {
      score += 0.42;
      addFactor('Very dry soil', 0.42);
    } else if (moisture < 35) {
      score += 0.25;
      addFactor('Dry soil', 0.25);
    } else if (moisture < 50) {
      score += 0.08;
      addFactor('Moderately dry soil', 0.08);
    } else if (moisture > 80) {
      score -= 0.42;
      addFactor('High soil moisture', -0.42);
    } else {
      factors.add('Soil moisture is not strongly indicating irrigation');
    }

    final ageYears = input.cropAgeDays / 365.25;
    if (ageYears < 1) {
      score += 0.08;
      addFactor('Crop age is under 1 year', 0.08);
    } else if (ageYears < 3) {
      score += 0.05;
      addFactor('Crop age is 1-3 years', 0.05);
    } else if (ageYears < 6) {
      score += 0.03;
      addFactor('Crop age is 3-6 years', 0.03);
    } else if (ageYears < 12) {
      score += 0.06;
      addFactor('Crop age is 6-12 years', 0.06);
    } else {
      score += 0.04;
      addFactor('Crop age is 12+ years', 0.04);
    }

    switch (input.growthStage) {
      case CropGrowthStage.establishment:
        score += 0.22;
      addFactor('Establishment stage increases water-stress sensitivity', 0.22);
      case CropGrowthStage.youngPalm:
        score += 0.18;
      addFactor('Young palm stage increases water-demand sensitivity', 0.18);
      case CropGrowthStage.juvenilePreBearing:
        score += 0.12;
      addFactor('Pre-bearing stage contributes to the water-demand score', 0.12);
      case CropGrowthStage.bearing:
        score += 0.16;
      addFactor('Bearing stage contributes to the water-demand score', 0.16);
      case CropGrowthStage.matureBearing:
        score += 0.10;
      addFactor('Mature bearing stage contributes to the water-demand score', 0.10);
    }

    final temperature = input.temperature;
    if (temperature != null) {
      if (temperature >= 36) {
        score += 0.18;
      addFactor('High temperature increases evapotranspiration pressure', 0.18);
      } else if (temperature >= 32) {
        score += 0.08;
      addFactor('Warm conditions increase water demand', 0.08);
      }
    }
    if (input.humidity != null && input.humidity! < 45) {
      score += 0.10;
      addFactor('Low humidity increases atmospheric demand', 0.10);
    }
    final rainfall = input.rainfall;
    if (rainfall != null) {
      if (rainfall >= 20) {
        score -= 0.40;
      addFactor('Recent/heavy rainfall reduces irrigation need', -0.40);
      } else if (rainfall >= 5) {
        score -= 0.12;
      addFactor('Recent rainfall reduces irrigation need', -0.12);
      }
    }
    final weather = input.weatherContext.trim().toLowerCase();
    if (weather.contains('rain') ||
        weather.contains('storm') ||
        weather.contains('wet')) {
      score -= 0.20;
      addFactor('Wet weather context suppresses irrigation', -0.20);
    } else if (weather.contains('dry') ||
        weather.contains('heat') ||
        weather.contains('hot')) {
      score += 0.12;
      addFactor('Dry/hot weather context increases water demand', 0.12);
    }

    final forecastRain = input.forecastPrecipitation24h;
    if (forecastRain != null) {
      if (forecastRain >= 8) {
        score -= 0.28;
      addFactor('Meaningful rainfall is forecast in the next 24 hours', -0.28);
      } else if (forecastRain >= 3) {
        score -= 0.12;
      addFactor('Rainfall is forecast in the next 24 hours', -0.12);
      }
    }

    final forecastProbability = input.forecastPrecipitationProbability24h;
    if (forecastProbability != null) {
      if (forecastProbability >= 70 && (forecastRain ?? 0) >= 3) {
        score -= 0.18;
      addFactor('High probability of rain supports delaying irrigation', -0.18);
      } else if (forecastProbability >= 50 && (forecastRain ?? 0) >= 1) {
        score -= 0.08;
      addFactor('Rain probability is elevated in the next 24 hours', -0.08);
      }
    }

    final forecastEt0 = input.forecastEt024h;
    if (forecastEt0 != null) {
      if (forecastEt0 >= 5) {
        score += 0.10;
      addFactor('High reference evapotranspiration increases water demand', 0.10);
      } else if (forecastEt0 >= 3) {
        score += 0.05;
      addFactor('Reference evapotranspiration adds moderate water demand', 0.05);
      }
    }

    final recent = input.recentIrrigation;
    if (recent.hasOccurred) {
      final elapsed = createdAt.difference(recent.startedAt!);
      if (elapsed.isNegative) {
        score -= 0.25;
      addFactor('Recent irrigation timestamp is in the future', -0.25);
      } else if (elapsed < const Duration(hours: 12)) {
        score -= 0.35;
      addFactor('Irrigation occurred within the last 12 hours', -0.35);
      } else if (elapsed < const Duration(hours: 24)) {
        score -= 0.18;
      addFactor('Irrigation occurred within the last 24 hours', -0.18);
      }
    }

    final clampedScore = score.clamp(-0.6, 1.0).toDouble();
    // A recent watering event is a safety cooldown, not merely one weighted
    // factor. Avoid recommending another irrigation cycle within 12 hours.
    final recentIrrigationCooldown =
        recent.hasOccurred &&
        !createdAt.difference(recent.startedAt!).isNegative &&
        createdAt.difference(recent.startedAt!) < const Duration(hours: 12);
    final recommended =
        clampedScore >= 0.30 && !recentIrrigationCooldown;
    final minutes = recommended
        ? (10 + math.max(0, clampedScore - 0.30) * 20).round()
        : 0;
    final suggestedDuration = Duration(minutes: minutes.clamp(0, 30));
    final confidence = recommended
        ? (0.55 + clampedScore * 0.35).clamp(0.55, 0.95).toDouble()
        : (0.55 + (0.30 - clampedScore).abs() * 0.30)
              .clamp(0.55, 0.95)
              .toDouble();
    factors.sort((a, b) => (weights[b] ?? 0).abs().compareTo((weights[a] ?? 0).abs()));
    final topFactors = factors.take(3).join('; ');
    final reason = recommended
        ? 'Irrigation is recommended because multiple signals indicate water demand: ' +
              topFactors +
              '.'
        : 'Irrigation is not recommended because the combined conditions do not indicate sufficient water demand: ' +
              topFactors +
              '.';

    return IrrigationDecision(
      decisionId: decisionId,
      mode: mode,
      irrigationRecommended: recommended,
      confidence: confidence,
      reason: reason,
      suggestedDuration: suggestedDuration,
      factors: List.unmodifiable(factors),
      createdAt: createdAt,
    );
  }
}
