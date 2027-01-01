"""Unit tests for the prototype irrigation safety rules.

Run from the backend directory with: python -m unittest discover -s tests
"""
import unittest
from datetime import timedelta

from app.irrigation_service import IrrigationService, utc_now


class IrrigationServiceTests(unittest.TestCase):
    def setUp(self):
        self.service = IrrigationService()
        self.device_id = "ARECA_SENSOR_TEST"

    def reading(self, moisture, *, valid=True, observed_at=None):
        return self.service.record_reading({
            "device_id": self.device_id,
            "farm_id": "FARM_TEST",
            "soil_moisture_percent": moisture,
            "soil_moisture_raw": 2500,
            "temperature_c": 28.0,
            "humidity_percent": 70.0,
            "rainfall_mm": 0.0,
            "sensor_valid": valid,
            "observed_at": observed_at or utc_now(),
        })

    def test_pump_defaults_off_without_reading(self):
        command = self.service.get_command(self.device_id)
        self.assertFalse(command["pump_on"])
        self.assertIn("no sensor reading", command["reason"].lower())

    def test_automatic_mode_starts_when_below_start_threshold(self):
        result = self.reading(24.0)
        self.assertTrue(result["command"]["pump_on"])

    def test_automatic_hysteresis_stops_above_stop_threshold(self):
        self.reading(24.0)
        held = self.reading(50.0)
        self.assertTrue(held["command"]["pump_on"])
        stopped = self.reading(60.0)
        self.assertFalse(stopped["command"]["pump_on"])

    def test_default_has_no_cooldown_after_moisture_stop(self):
        first = self.reading(20.0)
        self.assertEqual(first["settings"]["minimum_interval_minutes"], 0)
        self.assertTrue(first["command"]["pump_on"])
        self.assertFalse(self.reading(60.0)["command"]["pump_on"])
        self.assertTrue(self.reading(20.0)["command"]["pump_on"])

    def test_auto_runtime_limit_does_not_restart_on_next_poll(self):
        self.reading(20.0)
        with self.service._lock:
            self.service._devices[self.device_id]["pump_started_at"] = utc_now() - timedelta(seconds=31)
        self.assertFalse(self.service.get_command(self.device_id)["pump_on"])
        self.assertFalse(self.service.get_command(self.device_id)["pump_on"])
        self.assertFalse(self.reading(20.0)["command"]["pump_on"])
        self.assertFalse(self.reading(60.0)["command"]["pump_on"])
        self.assertTrue(self.reading(20.0)["command"]["pump_on"])

    def test_operator_can_rearm_auto_after_timeout(self):
        self.reading(20.0)
        with self.service._lock:
            self.service._devices[self.device_id]["pump_started_at"] = utc_now() - timedelta(seconds=31)
        self.assertFalse(self.service.get_command(self.device_id)["pump_on"])
        self.assertFalse(self.service.set_control(self.device_id, mode="manual", pump_on=False)["command"]["pump_on"])
        self.assertTrue(self.service.set_control(self.device_id, mode="auto")["command"]["pump_on"])

    def test_bench_mode_ignores_runtime_but_stops_when_wet(self):
        self.service = IrrigationService(bench_test_mode=True)
        result = self.reading(20.0)
        self.assertEqual(result["settings"]["maximum_run_seconds"], 0)
        self.assertEqual(result["settings"]["minimum_interval_minutes"], 0)
        self.assertTrue(result["command"]["pump_on"])
        with self.service._lock:
            self.service._devices[self.device_id]["pump_started_at"] = utc_now() - timedelta(seconds=120)
        self.assertTrue(self.service.get_command(self.device_id)["pump_on"])
        self.assertFalse(self.reading(60.0)["command"]["pump_on"])
        self.assertTrue(self.reading(20.0)["command"]["pump_on"])
        self.assertFalse(self.service.set_emergency_stop(self.device_id, True)["command"]["pump_on"])

    def test_bench_mode_manual_stops_when_wet(self):
        self.service = IrrigationService(bench_test_mode=True)
        self.reading(20.0)
        self.assertTrue(self.service.set_control(self.device_id, mode="manual", pump_on=True)["command"]["pump_on"])
        with self.service._lock:
            self.service._devices[self.device_id]["pump_started_at"] = utc_now() - timedelta(seconds=120)
        self.assertTrue(self.service.get_command(self.device_id)["pump_on"])
        self.assertFalse(self.reading(60.0)["command"]["pump_on"])
        self.assertFalse(self.reading(20.0)["command"]["pump_on"])

    def test_bench_mode_preserves_stale_sensor_gate(self):
        self.service = IrrigationService(bench_test_mode=True)
        self.assertFalse(self.reading(20.0, observed_at=utc_now() - timedelta(seconds=120))["command"]["pump_on"])

    def test_invalid_sensor_reading_blocks_pump(self):
        self.reading(24.0)
        result = self.reading(20.0, valid=False)
        self.assertFalse(result["command"]["pump_on"])
        self.assertIn("invalid", result["command"]["reason"].lower())

    def test_stale_sensor_reading_blocks_pump(self):
        result = self.reading(20.0, observed_at=utc_now() - timedelta(seconds=120))
        self.assertFalse(result["command"]["pump_on"])
        self.assertIn("stale", result["command"]["reason"].lower())

    def test_manual_control_respects_sensor_safety_and_emergency_stop(self):
        self.reading(50.0)
        requested = self.service.set_control(self.device_id, mode="manual", pump_on=True)
        self.assertTrue(requested["command"]["pump_on"])
        stopped = self.service.set_emergency_stop(self.device_id, True)
        self.assertFalse(stopped["command"]["pump_on"])
        cleared = self.service.set_emergency_stop(self.device_id, False)
        self.assertFalse(cleared["command"]["pump_on"])


    def test_auto_mode_waits_for_fresh_reading_after_emergency_stop_reset(self):
        self.service.update_settings(self.device_id, {"minimum_interval_minutes": 0})
        self.reading(20.0)
        self.assertTrue(self.service.get_command(self.device_id)["pump_on"])
        self.service.set_emergency_stop(self.device_id, True)
        cleared = self.service.set_emergency_stop(self.device_id, False)
        self.assertFalse(cleared["command"]["pump_on"])
        self.assertFalse(self.service.get_command(self.device_id)["pump_on"])
        resumed = self.reading(20.0)
        self.assertTrue(resumed["command"]["pump_on"])

    def test_manual_pump_has_maximum_runtime(self):
        self.reading(50.0)
        self.service.update_settings(self.device_id, {"maximum_run_seconds": 5})
        self.service.set_control(self.device_id, mode="manual", pump_on=True)
        # Simulate elapsed runtime without a sleep-based flaky test.
        with self.service._lock:
            self.service._devices[self.device_id]["pump_started_at"] = utc_now() - timedelta(seconds=6)
        command = self.service.get_command(self.device_id)
        self.assertFalse(command["pump_on"])
        self.assertIn("maximum continuous-run", command["reason"].lower())


if __name__ == "__main__":
    unittest.main()
