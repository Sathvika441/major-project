"""Isolated ML unit tests: no TFLite model, Firebase or network required."""
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

import numpy as np
from PIL import Image

from app import ml_service as ml


class ModelArtifactTests(unittest.TestCase):
    def setUp(self):
        ml.load_artifacts.cache_clear()
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        directory = Path(self.tmp.name)
        self.model = directory / "test.tflite"
        self.classes = directory / "classes.json"
        self.model.write_bytes(b"test-placeholder-not-a-real-model")
        self.classes.write_text(json.dumps(["Healthy_Trunk", "Stem_bleeding"]), encoding="utf-8")
        self.model_patch = patch.object(ml, "MODEL_PATH", self.model)
        self.names_patch = patch.object(ml, "CLASS_NAMES_PATH", self.classes)
        self.model_patch.start()
        self.names_patch.start()
        self.addCleanup(self.model_patch.stop)
        self.addCleanup(self.names_patch.stop)
        self.addCleanup(ml.load_artifacts.cache_clear)

    def interpreter(self, *, shape=(1, 224, 224, 3), input_dtype=np.float32, output_dtype=np.float32, outputs=2):
        fake = MagicMock()
        fake.get_input_details.return_value = [{"shape": np.array(shape), "dtype": input_dtype, "index": 0}]
        fake.get_output_details.return_value = [{"shape": np.array([1, outputs]), "dtype": output_dtype, "index": 1}]
        return fake

    def test_missing_model(self):
        self.model.unlink()
        with self.assertRaisesRegex(ml.ModelNotLoadedError, "ML model not found"):
            ml.load_artifacts()

    def test_missing_class_names(self):
        self.classes.unlink()
        with self.assertRaisesRegex(ml.ModelNotLoadedError, "Class names file not found"):
            ml.load_artifacts()

    def test_valid_artifacts_are_loaded_only_once(self):
        interpreter = self.interpreter()
        with patch.object(ml, "Interpreter", return_value=interpreter) as constructor:
            first = ml.load_artifacts()
            second = ml.load_artifacts()
        self.assertIs(first, second)
        self.assertEqual(first[1], ["Healthy_Trunk", "Stem_bleeding"])
        constructor.assert_called_once()
        interpreter.allocate_tensors.assert_called_once()

    def test_rejects_invalid_class_names_json(self):
        self.classes.write_text("{}", encoding="utf-8")
        with patch.object(ml, "Interpreter", return_value=self.interpreter()):
            with self.assertRaises(ml.ModelNotLoadedError):
                ml.load_artifacts()

    def test_rejects_class_count_mismatch(self):
        with patch.object(ml, "Interpreter", return_value=self.interpreter(outputs=3)):
            with self.assertRaisesRegex(ml.ModelNotLoadedError, "output classes"):
                ml.load_artifacts()

    def test_rejects_wrong_input_dtype(self):
        with patch.object(ml, "Interpreter", return_value=self.interpreter(input_dtype=np.uint8)):
            with self.assertRaisesRegex(ml.ModelNotLoadedError, "float32 model input"):
                ml.load_artifacts()

    def test_rejects_wrong_output_dtype(self):
        with patch.object(ml, "Interpreter", return_value=self.interpreter(output_dtype=np.uint8)):
            with self.assertRaisesRegex(ml.ModelNotLoadedError, "float32 model output"):
                ml.load_artifacts()

    def test_rejects_wrong_image_shape(self):
        with patch.object(ml, "Interpreter", return_value=self.interpreter(shape=(1, 128, 128, 3))):
            with self.assertRaisesRegex(ml.ModelNotLoadedError, "model input shape"):
                ml.load_artifacts()

    def test_interpreter_startup_failure_has_clear_error(self):
        with patch.object(ml, "Interpreter", side_effect=RuntimeError("unsupported operator")):
            with self.assertRaisesRegex(ml.ModelNotLoadedError, "unsupported operator"):
                ml.load_artifacts()


class ImagePredictionTests(unittest.TestCase):
    @staticmethod
    def image_bytes():
        image = Image.new("RGB", (12, 18), color=(10, 20, 30))
        buffer = io.BytesIO()
        image.save(buffer, format="PNG")
        return buffer.getvalue()

    def fake_interpreter(self):
        interpreter = MagicMock()
        interpreter.get_input_details.return_value = [{"index": 4}]
        interpreter.get_output_details.return_value = [{"index": 7}]
        interpreter.get_tensor.return_value = np.array([[0.2, 0.8]], dtype=np.float32)
        return interpreter

    def test_rgb_conversion_resize_tensor_and_sorted_predictions(self):
        interpreter = self.fake_interpreter()
        with patch.object(ml, "load_artifacts", return_value=(interpreter, ["Healthy_Trunk", "Stem_bleeding"])):
            result = ml.predict_image(self.image_bytes(), "test.png")
        self.assertEqual(result["prediction"], "Stem_bleeding")
        self.assertEqual(result["filename"], "test.png")
        self.assertEqual(result["predictions"][0]["class_name"], "Stem_bleeding")
        self.assertAlmostEqual(result["confidence"], 0.8, places=5)
        image_tensor = interpreter.set_tensor.call_args.args[1]
        self.assertEqual(image_tensor.shape, (1, 224, 224, 3))
        self.assertEqual(image_tensor.dtype, np.float32)
        np.testing.assert_array_equal(image_tensor[0, 0, 0], [10, 20, 30])
        interpreter.set_tensor.assert_called_once()
        interpreter.invoke.assert_called_once()

    def test_invalid_image_does_not_invoke_model(self):
        with patch.object(ml, "load_artifacts") as loader:
            with self.assertRaisesRegex(ValueError, "not a valid image"):
                ml.predict_image(b"not-an-image", "bad.jpg")
        loader.assert_not_called()

    def test_interpreter_failure_is_runtime_error(self):
        interpreter = self.fake_interpreter()
        interpreter.invoke.side_effect = RuntimeError("inference failed")
        with patch.object(ml, "load_artifacts", return_value=(interpreter, ["Healthy_Trunk", "Stem_bleeding"])):
            with self.assertRaisesRegex(RuntimeError, "failed during prediction"):
                ml.predict_image(self.image_bytes())


if __name__ == "__main__":
    unittest.main()
