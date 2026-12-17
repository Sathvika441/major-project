"""Additional isolated HTTP tests for device safety, persistence and app ownership.

Only mocked external Firestore access. No network, GPIO or actual pump is used.
"""
import os
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from fastapi.testclient import TestClient

from app import main
from app.irrigation_service import IrrigationService


class DeviceApiExtendedTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(main.app)
        self.token = {"X-Device-Token": "testing-only-device-token"}
        self.patches = [
            patch.dict(os.environ, {"ARECASMART_IOT_API_TOKEN": "testing-only-device-token"}),
            patch.object(main, "irrigation_service", IrrigationService()),
            patch.object(main.firestore_iot_store, "firebase_ready", return_value=False),
        ]
        for item in self.patches:
            item.start()

    def tearDown(self):
        for item in reversed(self.patches):
            item.stop()
        self.client.close()

    def test_valid_sensor_reading_is_accepted_and_default_command_is_safe(self):
        response = self.client.post(
            "/api/v1/sensors/readings", headers=self.token,
            json={"device_id": "device-1", "soil_moisture_percent": 55, "sensor_valid": True},
        )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["latest_reading"]["soil_moisture_percent"], 55)
        self.assertFalse(response.json()["command"]["pump_on"])

    def test_sensor_rejects_timestamp_more_than_sixty_seconds_ahead(self):
        future = (datetime.now(timezone.utc) + timedelta(minutes=3)).isoformat()
        result = self.client.post(
            "/api/v1/sensors/readings", headers=self.token,
            json={"device_id": "device-1", "soil_moisture_percent": 30, "observed_at": future},
        )
        self.assertEqual(result.status_code, 422)

    def test_sensor_rejects_invalid_raw_adc_value(self):
        result = self.client.post(
            "/api/v1/sensors/readings", headers=self.token,
            json={"device_id": "device-1", "soil_moisture_percent": 30, "soil_moisture_raw": 4096},
        )
        self.assertEqual(result.status_code, 422)

    def test_sensor_rejects_unexpected_extra_fields(self):
        result = self.client.post(
            "/api/v1/sensors/readings", headers=self.token,
            json={"device_id": "device-1", "soil_moisture_percent": 30, "untrusted_field": "no"},
        )
        self.assertEqual(result.status_code, 422)

    def test_sensor_saves_telemetry_when_firestore_enabled(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "save_reading") as save:
            response = self.client.post(
                "/api/v1/sensors/readings", headers=self.token,
                json={"device_id": "device-1", "soil_moisture_percent": 55},
            )
        self.assertEqual(response.status_code, 200)
        save.assert_called_once()

    def test_sensor_survives_firestore_write_failure(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "save_reading", side_effect=RuntimeError("offline")):
            result = self.client.post(
                "/api/v1/sensors/readings", headers=self.token,
                json={"device_id": "device-1", "soil_moisture_percent": 55},
            )
        self.assertEqual(result.status_code, 200)

    def test_device_history_limit_validation(self):
        response = self.client.get("/api/v1/devices/device-1/readings?limit=501", headers=self.token)
        self.assertEqual(response.status_code, 422)

    def test_device_history_returns_readings(self):
        self.client.post(
            "/api/v1/sensors/readings", headers=self.token,
            json={"device_id": "device-1", "soil_moisture_percent": 55},
        )
        response = self.client.get("/api/v1/devices/device-1/readings?limit=1", headers=self.token)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.json()["readings"]), 1)

    def test_device_status_persists_when_firestore_ready(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "save_status") as save:
            response = self.client.get("/api/v1/devices/device-1/status", headers=self.token)
        self.assertEqual(response.status_code, 200)
        save.assert_called_once()

    def test_device_status_survives_firestore_failure(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "save_status", side_effect=RuntimeError("offline")):
            response = self.client.get("/api/v1/devices/device-1/status", headers=self.token)
        self.assertEqual(response.status_code, 200)

    def test_emergency_stop_keeps_pump_off(self):
        response = self.client.post(
            "/api/v1/devices/device-1/emergency-stop",
            headers=self.token, json={"active": True},
        )
        self.assertEqual(response.status_code, 200)
        self.assertFalse(response.json()["command"]["pump_on"])

    def test_device_control_invalid_empty_payload(self):
        response = self.client.post(
            "/api/v1/devices/device-1/control", headers=self.token, json={},
        )
        self.assertEqual(response.status_code, 422)

    def test_settings_reject_inverted_thresholds(self):
        response = self.client.patch(
            "/api/v1/devices/device-1/settings", headers=self.token,
            json={"start_moisture_percent": 50, "stop_moisture_percent": 40},
        )
        self.assertEqual(response.status_code, 422)

    def test_settings_reject_invalid_value(self):
        response = self.client.patch(
            "/api/v1/devices/device-1/settings", headers=self.token,
            json={"maximum_run_seconds": 1000},
        )
        self.assertEqual(response.status_code, 422)

    def test_settings_accept_valid_thresholds(self):
        response = self.client.patch(
            "/api/v1/devices/device-1/settings", headers=self.token,
            json={"start_moisture_percent": 25, "stop_moisture_percent": 40},
        )
        self.assertEqual(response.status_code, 200)

    def test_app_rejects_claims_without_uid(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "verify_bearer_token", return_value={}):
            response = self.client.get(
                "/api/v1/app/devices/device-1/status",
                headers={"Authorization": "Bearer mock-token"},
            )
        self.assertEqual(response.status_code, 401)

    def test_app_authorization_store_failure_is_503(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "verify_bearer_token", return_value={"uid": "user-1"}), \
             patch.object(main.firestore_iot_store, "owns_device", side_effect=RuntimeError("offline")):
            response = self.client.get(
                "/api/v1/app/devices/device-1/status",
                headers={"Authorization": "Bearer mock-token"},
            )
        self.assertEqual(response.status_code, 503)

    def test_app_owned_device_reads_persisted_status(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "verify_bearer_token", return_value={"uid": "user-1"}), \
             patch.object(main.firestore_iot_store, "owns_device", return_value=True), \
             patch.object(main.firestore_iot_store, "get_status", return_value={"farmId": "farm-1"}), \
             patch.object(main.firestore_iot_store, "get_latest_reading", return_value={"soil_moisture_percent": 41}), \
             patch.object(main.firestore_iot_store, "save_status") as save:
            response = self.client.get(
                "/api/v1/app/devices/device-1/status",
                headers={"Authorization": "Bearer mock-token"},
            )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["farm_id"], "farm-1")
        self.assertEqual(response.json()["latest_reading"]["soil_moisture_percent"], 41)
        save.assert_called_once()

    def test_app_owned_device_reads_firestore_history(self):
        expected = {"device_id": "device-1", "count": 0, "readings": [], "storage": "firestore"}
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "verify_bearer_token", return_value={"uid": "user-1"}), \
             patch.object(main.firestore_iot_store, "owns_device", return_value=True), \
             patch.object(main.firestore_iot_store, "get_history", return_value=expected):
            response = self.client.get(
                "/api/v1/app/devices/device-1/readings",
                headers={"Authorization": "Bearer mock-token"},
            )
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json(), expected)

    def test_app_history_firestore_failure_is_503(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "verify_bearer_token", return_value={"uid": "user-1"}), \
             patch.object(main.firestore_iot_store, "owns_device", return_value=True), \
             patch.object(main.firestore_iot_store, "get_history", side_effect=RuntimeError("not configured")):
            response = self.client.get(
                "/api/v1/app/devices/device-1/readings",
                headers={"Authorization": "Bearer mock-token"},
            )
        self.assertEqual(response.status_code, 503)


if __name__ == "__main__":
    unittest.main()
