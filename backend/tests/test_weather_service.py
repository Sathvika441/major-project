"""Offline tests for Open-Meteo location selection, cache, normalization and failures."""
import io
import json
import unittest
from datetime import datetime, timedelta, timezone
from urllib.error import HTTPError, URLError
from unittest.mock import MagicMock, patch

from app import weather_service as weather


class WeatherServiceContractTests(unittest.TestCase):
    def setUp(self):
        self.service = weather.OpenMeteoWeatherService()
        self.location = {
            "name": "Test Farm", "latitude": 12.2958, "longitude": 76.6394,
            "resolved_level": "coordinates", "match_score": None,
        }

    def test_coordinate_weather_uses_cache_within_ttl(self):
        forecast = {"current": {"temperature_2m": 27}, "hourly": {}, "daily": {}}
        with patch.object(self.service, "_reverse_geocode", return_value={"locality": "Test village", "district": "Mysuru"}) as reverse, \
             patch.object(self.service, "_fetch_forecast", return_value=forecast) as fetch:
            first = self.service.get_weather(lat=12.2958, lon=76.6394)
            second = self.service.get_weather(lat=12.2958, lon=76.6394)
        self.assertIs(first, second)
        self.assertEqual(first["location"]["name"], "Test village")
        self.assertEqual(first["location"]["district"], "Mysuru")
        self.assertEqual(first["current"]["temperature"], 27.0)
        reverse.assert_called_once()
        fetch.assert_called_once()

    def test_expired_cache_triggers_refresh(self):
        key = self.service._location_key("Karnataka", "", "", "", "Farm", 12.3, 76.6)
        self.service._cache[key] = (datetime.now(timezone.utc) - weather.CACHE_TTL - timedelta(seconds=1), {"stale": True})
        with patch.object(self.service, "_fetch_forecast", return_value={"current": {}, "hourly": {}, "daily": {}}) as fetch:
            result = self.service.get_weather(location="Farm", lat=12.3, lon=76.6)
        self.assertNotEqual(result, {"stale": True})
        fetch.assert_called_once()

    def test_missing_half_of_coordinate_pair_rejected(self):
        with self.assertRaisesRegex(weather.WeatherServiceError, "Both latitude and longitude"):
            self.service.get_weather(lat=12.3)
        with self.assertRaisesRegex(weather.WeatherServiceError, "Both latitude and longitude"):
            self.service.get_weather(lon=76.6)

    def test_named_location_uses_geocoder(self):
        geocoded = {
            "name": "Mysuru", "latitude": 12.3, "longitude": 76.6,
            "resolved_level": "district", "match_score": 180,
        }
        with patch.object(self.service, "_resolve_location", return_value=geocoded) as resolve, \
             patch.object(self.service, "_fetch_forecast", return_value={"current": {}, "hourly": {}, "daily": {}}):
            result = self.service.get_weather(district="Mysuru")
        self.assertEqual(result["location"]["name"], "Mysuru")
        self.assertEqual(result["location"]["resolved_level"], "district")
        resolve.assert_called_once()

    def test_default_location_resolves_shivamogga(self):
        geocoded = {
            "name": "Shivamogga", "latitude": 13.9, "longitude": 75.6,
            "resolved_level": "district", "match_score": 180,
        }
        with patch.object(self.service, "_resolve_location", return_value=geocoded) as resolve, \
             patch.object(self.service, "_fetch_forecast", return_value={"current": {}, "hourly": {}, "daily": {}}):
            self.service.get_weather()
        self.assertEqual(resolve.call_args.kwargs["district"], "Shivamogga")

    def test_geocoding_prefers_highest_scoring_valid_match(self):
        candidates = [
            {"name": "Mysuru", "admin1": "Karnataka", "latitude": 12.3, "longitude": 76.6, "feature_code": "PPL"},
            {"name": "Mysuru", "admin1": "Other", "latitude": 1, "longitude": 1},
        ]
        with patch.object(self.service, "_geocode", return_value=candidates):
            result = self.service._resolve_location(
                state="Karnataka", district="Mysuru", taluk="", village=""
            )
        self.assertEqual(result["latitude"], 12.3)
        self.assertEqual(result["resolved_level"], "district")

    def test_geocoding_rejects_unrelated_matches(self):
        with patch.object(self.service, "_geocode", return_value=[{
            "name": "Unrelated", "admin1": "Other", "latitude": 0, "longitude": 0,
        }]):
            with self.assertRaisesRegex(weather.WeatherServiceError, "Could not resolve location"):
                self.service._resolve_location(
                    state="Karnataka", district="Mysuru", taluk="", village=""
                )

    def test_reverse_geocoding_fails_open_for_weather(self):
        with patch.object(self.service, "_get_json", side_effect=weather.WeatherServiceError("geocoder unavailable")):
            self.assertEqual(self.service._reverse_geocode(12.3, 76.6), {})

    def test_hourly_daily_normalization_preserves_missing_as_none(self):
        forecast = {
            "current": {"temperature_2m": 25, "relative_humidity_2m": 65, "wind_speed_10m": 10, "weather_code": 1},
            "hourly": {"time": ["2026-12-17T08:00"], "temperature_2m": [None], "precipitation_probability": [0]},
            "daily": {"time": ["2026-12-17"], "temperature_2m_max": [32], "precipitation_sum": [None]},
        }
        result = self.service._normalize(
            forecast=forecast, location=self.location, state="Karnataka",
            district="Mysuru", taluk="", village="", locality="Test Farm",
        )
        self.assertIsNone(result["hourly"][0]["temperature"])
        self.assertIsNone(result["daily"][0]["precipitation_mm"])
        self.assertEqual(result["daily"][0]["temperature_max"], 32.0)
        self.assertEqual(result["source"], "Open-Meteo")

    def test_provider_error_payload_raises(self):
        response = MagicMock()
        response.read.return_value = json.dumps({"error": True, "reason": "bad request"}).encode()
        response.__enter__.return_value = response
        with patch.object(weather, "urlopen", return_value=response):
            with self.assertRaisesRegex(weather.WeatherServiceError, "bad request"):
                self.service._get_json("https://example.invalid/test")

    def test_provider_network_failure_is_normalized(self):
        with patch.object(weather, "urlopen", side_effect=URLError("offline")):
            with self.assertRaisesRegex(weather.WeatherServiceError, "temporarily unavailable"):
                self.service._get_json("https://example.invalid/test")

    def test_provider_http_failure_contains_status(self):
        failure = HTTPError("https://example.invalid/test", 502, "Bad Gateway", {}, io.BytesIO(b"upstream error"))
        with patch.object(weather, "urlopen", side_effect=failure):
            with self.assertRaisesRegex(weather.WeatherServiceError, "502"):
                self.service._get_json("https://example.invalid/test")

    def test_location_cache_key_rounds_coordinates(self):
        a = self.service._location_key("Karnataka", "", "", "", "", 12.2958, 76.6394)
        b = self.service._location_key("Karnataka", "", "", "", "", 12.296, 76.64)
        self.assertEqual(a, b)

    def test_safe_numeric_helpers(self):
        self.assertIsNone(self.service._number("bad"))
        self.assertEqual(self.service._number(1), 1.0)
        self.assertIsNone(self.service._int_at([], 4))
        self.assertIsNone(self.service._number_at([1], 10))

    def test_rain_forecast_guidance_flags_field_work_risk(self):
        guidance = self.service._guidance(80, 5, 30, 90, 95, 10)
        self.assertEqual(guidance["spraying"], "Avoid")
        self.assertEqual(guidance["drying"], "Avoid")
        self.assertEqual(guidance["irrigation"], "Not required")


if __name__ == "__main__":
    unittest.main()
