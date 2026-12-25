from pathlib import Path
import json
import numpy as np
import tensorflow as tf
from PIL import Image

base_dir = Path(__file__).resolve().parent
models_dir = base_dir / "ML model" / "models"

# Load original model
keras_model = tf.keras.models.load_model(
    models_dir / "arecanut_model.keras",
    compile=False
)

# Load converted model
interpreter = tf.lite.Interpreter(
    model_path=str(models_dir / "arecanut_model.tflite"),
    num_threads=1
)
interpreter.allocate_tensors()

input_details = interpreter.get_input_details()
output_details = interpreter.get_output_details()

# Load existing disease classes
class_names = json.loads(
    (models_dir / "class_names.json").read_text(
        encoding="utf-8"
    )
)

# Select a real test image
image_path = input("Enter arecanut leaf image path: ")
image_path = image_path.strip().strip('"')

img = Image.open(image_path).convert("RGB")
img = img.resize((224, 224), Image.Resampling.NEAREST)

img_array = np.expand_dims(
    np.asarray(img, dtype=np.float32),
    axis=0
)

# Original Keras prediction
keras_result = keras_model.predict(
    img_array, verbose=0
)[0]

# TensorFlow Lite prediction
interpreter.set_tensor(
    input_details[0]["index"],
    img_array
)
interpreter.invoke()

tflite_result = interpreter.get_tensor(
    output_details[0]["index"]
)[0]

keras_index = int(np.argmax(keras_result))
tflite_index = int(np.argmax(tflite_result))

print("\n----- KERAS MODEL -----")
print("Prediction:", class_names[keras_index])
print("Confidence:", float(keras_result[keras_index]))

print("\n----- TFLITE MODEL -----")
print("Prediction:", class_names[tflite_index])
print("Confidence:", float(tflite_result[tflite_index]))

print("\n----- COMPARISON -----")
print("Maximum difference:",
      np.max(np.abs(keras_result - tflite_result)))

print("Input dtype:", input_details[0]["dtype"])
print("Output dtype:", output_details[0]["dtype"])

if keras_index == tflite_index:
    print("PASS: Both models predict the same class.")
else:
    print("FAIL: Predictions are different.")
