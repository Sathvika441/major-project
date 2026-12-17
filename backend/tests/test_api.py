"""HTTP-level regression tests for ArecaSmart FastAPI.

Run from backend/: python -m unittest discover -s tests -v
Requires: python -m pip install -r requirements-test.txt

External weather, Firebase, and ML inference are mocked. No real pump commands,
network calls, Firebase writes or model downloads are performed.
"""
import os
import unittest
from collections import defaultdict, deque
from unittest.mock import patch

from fastapi.testclient import TestClient

from app import main
from app.irrigation_service import IrrigationService
from app.ml_service import ModelNotLoadedError
from app.weather_service import WeatherServiceError


class ApiTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(main.app)
        # Prevent previous tests from affecting per-IP rate-limit assertions.
        main._predict_hits.clear()
        self.token = {"X-Device-Token": "testing-local-only-token"}
        self.env = patch.dict(os.environ, {"ARECASMART_IOT_API_TOKEN": ""})
        self.env.start()
        self.firebase = patch.object(main.firestore_iot_store, "firebase_ready", return_value=False)
        self.firebase.start()
        # Each test gets a private simulated irrigation state.
        self.service = patch.object(main, "irrigation_service", IrrigationService())
        self.service.start()

    def tearDown(self):
        self.service.stop()
        self.firebase.stop()
        self.env.stop()
        main._predict_hits.clear()
        self.client.close()

    def upload(self, filename, contents):
        return self.client.post(
            "/api/v1/predict/image",
            files={"file": (filename, contents, "application/octet-stream")},
        )

    def test_health_reports_model_and_optional_integrations(self):
        with patch.object(main, "load_artifacts", return_value=(object(), ["Healthy_Trunk"])):
            result = self.client.get("/health")
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.json(), {
            "status": "ok", "ml": "ready",
            "iot": "unconfigured", "firestore_iot": "unconfigured",
        })

    def test_health_stays_available_when_ml_is_missing(self):
        with patch.object(main, "load_artifacts", side_effect=ModelNotLoadedError("missing")):
            result = self.client.get("/health")
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.json()["ml"], "unavailable")

    def test_openapi_exposes_prediction_and_weather_routes(self):
        result = self.client.get("/openapi.json")
        self.assertEqual(result.status_code, 200)
        paths = result.json()["paths"]
        self.assertIn("/api/v1/predict/image", paths)
        self.assertIn("/api/v1/weather", paths)

    def test_docs_served(self):
        self.assertEqual(self.client.get("/docs").status_code, 200)

    def test_valid_image_prediction_response(self):
        prediction = {
            "filename": "sample.jpg", "prediction": "Healthy_Trunk",
            "confidence": 0.9,
            "predictions": [{"class_name": "Healthy_Trunk", "confidence": 0.9}],
            "model": "arecanut_model.tflite",
        }
        with patch.object(main, "predict_image", return_value=prediction) as infer:
            result = self.upload("sample.jpg", b"mock-model-input")
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.json()["prediction"], "Healthy_Trunk")
        self.assertEqual(result.json()["image_reference"]["stored"], False)
        self.assertIn("guidance", result.json())
        self.assertIn("predicted_at", result.json())
        infer.assert_called_once_with(b"mock-model-input", "sample.jpg")

    def test_rejects_unsupported_extension(self):
        result = self.upload("readme.txt", b"text")
        self.assertEqual(result.status_code, 400)
        self.assertIn("JPG", result.json()["detail"])

    def test_rejects_empty_image(self):
        result = self.upload("empty.jpg", b"")
        self.assertEqual(result.status_code, 400)
        self.assertIn("empty", result.json()["detail"])

    def test_rejects_corrupt_image(self):
        with patch.object(main, "predict_image", side_effect=ValueError("The uploaded file is not a valid image.")):
            result = self.upload("corrupt.jpg", b"not a JPEG")
        self.assertEqual(result.status_code, 400)
        self.assertIn("not a valid image", result.json()["detail"])

    def test_rejects_missing_image(self):
        result = self.client.post("/api/v1/predict/image")
        self.assertEqual(result.status_code, 422)

    def test_rejects_oversized_image_before_model_invocation(self):
        with patch.object(main, "predict_image") as infer:
            result = self.upload("large.jpg", b"x" * (10 * 1024 * 1024 + 1))
        self.assertEqual(result.status_code, 413)
        infer.assert_not_called()

    def test_predict_when_ml_unavailable(self):
        with patch.object(main, "predict_image", side_effect=ModelNotLoadedError("model unavailable")):
            result = self.upload("sample.png", b"valid-extension")
        self.assertEqual(result.status_code, 503)

    def test_prediction_rate_limit_applies_even_to_invalid_uploads(self):
        with patch.object(main.time, "monotonic", return_value=1000):
            codes = [self.upload("bad.txt", b"not-image").status_code for _ in range(13)]
        self.assertEqual(codes[:12], [400] * 12)
        self.assertEqual(codes[12], 429)

    def test_weather_response_from_service(self):
        expected = {"location": "Test locality", "forecast": []}
        with patch.object(main.weather_service, "get_weather", return_value=expected) as weather:
            result = self.client.get("/api/v1/weather?lat=12.2958&lon=76.6394")
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.json(), expected)
        self.assertEqual(weather.call_args.kwargs["lat"], 12.2958)

    def test_weather_rejects_out_of_range_coordinates(self):
        with patch.object(main.weather_service, "get_weather") as weather:
            result = self.client.get("/api/v1/weather?lat=100&lon=200")
        self.assertEqual(result.status_code, 422)
        weather.assert_not_called()

    def test_weather_upstream_failure_is_502(self):
        with patch.object(main.weather_service, "get_weather", side_effect=WeatherServiceError("upstream failed")):
            result = self.client.get("/api/v1/weather?lat=12.2958&lon=76.6394")
        self.assertEqual(result.status_code, 502)

    def test_device_endpoint_disabled_without_token_configuration(self):
        result = self.client.get("/api/v1/devices/test-device/command")
        self.assertEqual(result.status_code, 503)

    def test_device_endpoint_rejects_wrong_token(self):
        with patch.dict(os.environ, {"ARECASMART_IOT_API_TOKEN": "testing-local-only-token"}):
            result = self.client.get(
                "/api/v1/devices/test-device/command",
                headers={"X-Device-Token": "wrong-token"},
            )
        self.assertEqual(result.status_code, 401)

    def test_device_command_defaults_to_pump_off_with_valid_token(self):
        with patch.dict(os.environ, {"ARECASMART_IOT_API_TOKEN": "testing-local-only-token"}):
            result = self.client.get(
                "/api/v1/devices/test-device/command", headers=self.token,
            )
        self.assertEqual(result.status_code, 200)
        self.assertIs(result.json()["pump_on"], False)

    def test_sensor_reading_rejects_out_of_range_moisture(self):
        with patch.dict(os.environ, {"ARECASMART_IOT_API_TOKEN": "testing-local-only-token"}):
            result = self.client.post(
                "/api/v1/sensors/readings",
                headers=self.token,
                json={"device_id": "test-device", "soil_moisture_percent": 101},
            )
        self.assertEqual(result.status_code, 422)

    def test_device_control_requires_explicit_mode(self):
        with patch.dict(os.environ, {"ARECASMART_IOT_API_TOKEN": "testing-local-only-token"}):
            result = self.client.post(
                "/api/v1/devices/test-device/control",
                headers=self.token, json={"pump_on": True},
            )
        self.assertEqual(result.status_code, 422)

    def test_app_api_requires_firebase_configuration(self):
        result = self.client.get("/api/v1/app/devices/test-device/status")
        self.assertEqual(result.status_code, 503)

    def test_app_api_rejects_unowned_device(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "verify_bearer_token", return_value={"uid": "user-1"}), \
             patch.object(main.firestore_iot_store, "owns_device", return_value=False):
            result = self.client.get(
                "/api/v1/app/devices/test-device/status",
                headers={"Authorization": "Bearer isolated-test-token"},
            )
        self.assertEqual(result.status_code, 403)

    def test_app_api_rejects_invalid_firebase_token(self):
        with patch.object(main.firestore_iot_store, "firebase_ready", return_value=True), \
             patch.object(main.firestore_iot_store, "verify_bearer_token", side_effect=ValueError("invalid")):
            result = self.client.get(
                "/api/v1/app/devices/test-device/status",
                headers={"Authorization": "Bearer invalid"},
            )
        self.assertEqual(result.status_code, 401)


if __name__ == "__main__":
    unittest.main()
