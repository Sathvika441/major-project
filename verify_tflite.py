from pathlib import Path
import json
import numpy as np
import tensorflow as tf
from PIL import Image

models_dir = Path(__file__).resolve().parent / "ML model" / "models"

keras_model = tf.keras.models.load_model(
    models_dir / "arecanut_model.keras",
    compile=False
)

interpreter = tf.lite.Interpreter(
    model_path=str(models_dir / "arecanut_model.tflite"),
    num_threads=1
)
interpreter.allocate_tensors()

input_details = interpreter.get_input_details()
output_details = interpreter.get_output_details()

class_names = json.loads(
    (models_dir / "class_names.json").read_text(encoding="utf-8")
)

image_path = input("Enter arecanut leaf image path: ").strip().strip('"')

img = Image.open(image_path).convert("RGB")
img = img.resize((224, 224), Image.Resampling.NEAREST)

img_array = np.expand_dims(
    np.asarray(img, dtype=np.float32), axis=0
)

keras_result = keras_model.predict(img_array, verbose=0)[0]

interpreter.set_tensor(input_details[0]["index"], img_array)
interpreter.invoke()

tflite_result = interpreter.get_tensor(
    output_details[0]["index"]
)[0]

keras_index = int(np.argmax(keras_result))
tflite_index = int(np.argmax(tflite_result))

print("\nKeras prediction:", class_names[keras_index])
print("Keras confidence:", float(keras_result[keras_index]))

print("\nTFLite prediction:", class_names[tflite_index])
print("TFLite confidence:", float(tflite_result[tflite_index]))

print("\nMaximum difference:",
      np.max(np.abs(keras_result - tflite_result)))

if keras_index == tflite_index:
    print("PASS: Both models predict the same class.")
else:
    print("FAIL: Predictions are different.")
