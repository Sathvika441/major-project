from pathlib import Path
import tensorflow as tf

base_dir = Path(__file__).resolve().parent

model_path = base_dir / "ML model/models/arecanut_model.keras"
output_path = base_dir / "ML model/models/arecanut_model.tflite"

model = tf.keras.models.load_model(
    model_path,
    compile=False
)

converter = tf.lite.TFLiteConverter.from_keras_model(model)

tflite_model = converter.convert()

output_path.write_bytes(tflite_model)

print("Model converted successfully!")
print(f"Saved to: {output_path}")
print(f"Size: {output_path.stat().st_size / 1024**2:.2f} MB")
