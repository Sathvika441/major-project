"""Lightweight ML inference service for arecanut disease detection."""

from functools import lru_cache
from threading import RLock
import io
import json
from pathlib import Path

import numpy as np
from PIL import Image, UnidentifiedImageError



BASE_DIR = Path(__file__).resolve().parents[2]
ML_MODEL_DIR = BASE_DIR / "ML model"

MODEL_PATH = ML_MODEL_DIR / "models" / "arecanut_model.tflite"
CLASS_NAMES_PATH = ML_MODEL_DIR / "models" / "class_names.json"

IMG_SIZE = (224, 224)
INFERENCE_LOCK = RLock()


class ModelNotLoadedError(RuntimeError):
    """Raised when the trained ML model cannot be loaded."""


def _resolve_interpreter():
    """Import an inference runtime only when ML is actually requested."""
    try:
        from tflite_runtime.interpreter import Interpreter
        return Interpreter
    except Exception:
        # Windows normally uses TensorFlow rather than tflite-runtime.
        try:
            import tensorflow as tf
            return tf.lite.Interpreter
        except Exception as exc:
            raise ModelNotLoadedError(
                "TensorFlow Lite runtime unavailable. Install the backend "
                "requirements in a clean Python environment and verify "
                "tensorflow.lite.Interpreter on Windows."
            ) from exc


@lru_cache(maxsize=1)
def load_artifacts():
    """Load the TensorFlow Lite model and class names."""

    if not MODEL_PATH.exists():
        raise ModelNotLoadedError(
            f"ML model not found at: {MODEL_PATH}"
        )

    if not CLASS_NAMES_PATH.exists():
        raise ModelNotLoadedError(
            f"Class names file not found at: {CLASS_NAMES_PATH}"
        )

    Interpreter = _resolve_interpreter()
    try:
        interpreter = Interpreter(
            model_path=str(MODEL_PATH),
            num_threads=1
        )
        interpreter.allocate_tensors()

        class_names = json.loads(
            CLASS_NAMES_PATH.read_text(encoding="utf-8")
        )

        input_details = interpreter.get_input_details()[0]
        output_details = interpreter.get_output_details()[0]

        if not isinstance(class_names, list) or not class_names:
            raise ValueError("Invalid class names.")

        if output_details["shape"][-1] != len(class_names):
            raise ValueError("Model output classes do not match.")

        if input_details["dtype"] != np.float32:
            raise ValueError("Expected float32 model input.")

        if output_details["dtype"] != np.float32:
            raise ValueError("Expected float32 model output.")

        if tuple(input_details["shape"]) != (1, 224, 224, 3):
            raise ValueError("Unexpected model input shape.")

    except Exception as exc:
        raise ModelNotLoadedError(
            f"Failed to load TensorFlow Lite model: {exc}"
        ) from exc

    return interpreter, [str(name) for name in class_names]


def predict_image(
    image_bytes: bytes,
    filename: str | None = None,
) -> dict:
    """Run disease prediction on an uploaded image."""

    try:
        with Image.open(io.BytesIO(image_bytes)) as source:
            img = source.convert("RGB")
            img = img.resize(
                IMG_SIZE,
                Image.Resampling.NEAREST
            )

        img_array = np.expand_dims(
            np.asarray(img, dtype=np.float32),
            axis=0
        )

    except (UnidentifiedImageError, OSError, ValueError) as exc:
        raise ValueError(
            "The uploaded file is not a valid image."
        ) from exc

    with INFERENCE_LOCK:
        interpreter, class_names = load_artifacts()

        try:
            input_details = interpreter.get_input_details()[0]
            output_details = interpreter.get_output_details()[0]

            # MobileNetV2 preprocessing is already in the model.
            interpreter.set_tensor(
                input_details["index"],
                img_array
            )

            interpreter.invoke()

            predictions = interpreter.get_tensor(
                output_details["index"]
            )[0].copy()

        except Exception as exc:
            raise RuntimeError(
                "The trained ML model failed during prediction."
            ) from exc

    predicted_index = int(np.argmax(predictions))

    ranked_predictions = [
        {
            "class_name": class_names[index],
            "confidence": float(predictions[index]),
        }
        for index in np.argsort(predictions)[::-1]
    ]

    return {
        "filename": filename,
        "prediction": class_names[predicted_index],
        "confidence": float(predictions[predicted_index]),
        "predictions": ranked_predictions,
        "model": MODEL_PATH.name,
    }
