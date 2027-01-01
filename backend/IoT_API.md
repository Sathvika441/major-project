# ArecaSmart IoT API and Firebase integration

The backend accepts ESP32 telemetry, evaluates rule-driven irrigation safety conditions, and exposes separate endpoints for the ESP32 and the signed-in Flutter application.

## Security and storage

- The ESP32 uses the server-configured `ARECASMART_IOT_API_TOKEN` as `X-Device-Token`. Keep this secret out of source control.
- The Flutter app uses a Firebase ID token in `Authorization: Bearer <token>`. It must never contain or send the ESP32 device token.
- App endpoints verify the Firebase ID token and verify that the device's `deviceId` exists under `users/{uid}/farms/{farmId}/devices`.
- When Firebase Admin is configured, readings are stored in `iot_devices/{device_id}` and `iot_devices/{device_id}/readings`. History survives backend restarts.
- **Current limitation:** irrigation commands, settings and event evaluation still use in-memory state. After a backend restart, the command state initializes with the pump OFF and settings return to defaults. Firestore stores readings and a status snapshot; it does not yet restore irrigation settings or command state.
- If Firestore is not configured, Firebase-authenticated app endpoints and persisted history are unavailable (HTTP 503).
- Default moisture thresholds and run limits are demonstration values, not agronomic advice. Calibrate sensors and validate thresholds for the actual crop, soil and irrigation system.
- Software emergency stop does not replace a physical emergency-stop switch, suitable pump driver, or correctly rated power supply. The networked firmware and pump safety have not been verified end to end.

## Configure the backend (PowerShell)

Install dependencies from the `backend` directory:

```powershell
pip install -r requirements.txt
```

Set the Firebase project ID, a service-account credential path kept outside the repository, and the ESP32-only token:

```powershell
$env:FIREBASE_PROJECT_ID = "your-firebase-project-id"
$env:GOOGLE_APPLICATION_CREDENTIALS = "C:\secure\path\firebase-admin-service-account.json"
$env:ARECASMART_IOT_API_TOKEN = "your-long-random-device-token"
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

Use the same Firebase project in the Flutter app and backend. For deployment, prefer Application Default Credentials/workload identity over a downloaded service-account key. Never commit service-account JSON or real tokens. The template is in `backend/.env.example`.

## ESP32 endpoints

Every endpoint in this section requires `X-Device-Token`.

| Method | Path | Purpose |
|---|---|---|
| POST | `/api/v1/sensors/readings` | Validate and ingest a sensor reading |
| GET | `/api/v1/devices/{device_id}/command` | Return mode, pump target and emergency-stop state |
| POST | `/api/v1/devices/{device_id}/control` | Set auto/manual mode or request manual ON/OFF |
| POST | `/api/v1/devices/{device_id}/emergency-stop` | Activate or clear emergency stop |
| PATCH | `/api/v1/devices/{device_id}/settings` | Update thresholds and safety limits |
| GET | `/api/v1/devices/{device_id}/readings?limit=100` | Return recent in-memory readings |
| GET | `/api/v1/devices/{device_id}/status` | Return current command and device status |

## Flutter app endpoints

Every endpoint in this section requires `Authorization: Bearer <Firebase ID token>`. The backend verifies device ownership against the signed-in user's `users/{uid}/farms/{farmId}/devices` collection.

| Method | Path | Purpose |
|---|---|---|
| GET | `/api/v1/app/devices/{device_id}/status` | Return current command, status and latest reading |
| GET | `/api/v1/app/devices/{device_id}/readings?limit=50` | Read persisted sensor history |
| POST | `/api/v1/app/devices/{device_id}/control` | Set mode or request manual pump control |
| POST | `/api/v1/app/devices/{device_id}/emergency-stop` | Activate or clear emergency stop |

Example manual pump request:

```http
POST /api/v1/app/devices/ARECA_SENSOR_001/control
Authorization: Bearer <Firebase ID token>
Content-Type: application/json

{"mode":"manual","pump_on":true}
```

A valid request does not guarantee that the pump will turn on. Invalid/stale readings, emergency stop, runtime limits and other safety gates can keep it OFF. Clearing emergency stop does not directly start the pump; a fresh sensor reading is required before normal control resumes.

## Firmware contract

Reference sketch: `hardware/esp32/ArecaSmart_Irrigation.ino`. It sends validated telemetry, polls the device-token command endpoint, treats backend `pump_on` as authoritative, and fails OFF when Wi-Fi or the last command becomes stale. It also has an independent local maximum runtime cap. The standalone GPIO15 relay and GPIO34 sensor tests were reported successful; this networked sketch still needs compilation and end-to-end bench verification.

## Firestore layout

- **Identity:** Firebase Authentication UID is the user boundary. The backend verifies Firebase ID tokens for app routes.
- **Farm profile:** `users/{uid}/farms/{farmId}` stores the user's farm metadata. Plot records live at `users/{uid}/farms/{farmId}/plots/{plotId}`.
- **Registered device:** `users/{uid}/farms/{farmId}/devices/{deviceDocumentId}` stores `userId`, `farmId`, optional `plotId`, the physical `deviceId`, and `isActive`.
- **Device snapshot:** `iot_devices/{deviceId}` stores backend-owned `latestReading`, `status`, `userId` and `farmId` relationship fields when there is exactly one matching registration.
- **Reading history:** `iot_devices/{deviceId}/readings/{readingId}` stores each durable telemetry reading independently.

### Data integrity rules

1. The authenticated UID must match the owner path `users/{uid}/farms/{farmId}/devices/{deviceDocumentId}`, and the registered document's `userId` must match that UID.
2. The physical `deviceId` must resolve to exactly one registered device for app access. Zero matches, inactive registrations, or duplicate matches are denied.
3. A registered device's `farmId` is the source of truth for its farm association. Incoming telemetry must not silently reassign a registered device to another farm.
4. Flutter device cards consume `latestReading` using camelCase keys: `soilMoisture`, `temperature`, `humidity`, `rainfall`, and ISO-8601 `timestamp`. Backend telemetry uses snake_case fields internally; the persistence adapter maps between them.
5. Sensor history is durable. Irrigation command/settings evaluation remains in-memory and resets to safe pump-OFF defaults after a backend restart. Firestore status snapshots do not currently restore complete command/settings state.

The backend uses Firebase Admin credentials and does not rely on client Firestore security rules for its server-side writes. Keep service-account JSON outside the repository. Device registration and farm/plot records remain user-scoped in Firestore; do not embed the shared ESP32 device token in Flutter.


## Local development status notes

The `/health` response reports `firestore_iot` and `iot` independently. `firestore_iot: enabled` means the Firebase Admin/Firestore client can be configured; it does not by itself prove that a particular user owns a device. `iot: unconfigured` means `ARECASMART_IOT_API_TOKEN` is unset or blank. Set this server-side token to a long random secret and configure the same value on the trusted ESP32; never embed it in Flutter or commit it to source control. Until this token is configured, ESP32 device-token routes remain disabled (HTTP 503).

## Bench integration (GPIO15 prototype)

1. Disconnect the pump battery. Use GPIO34 for sensor AO, GPIO15 for active-low relay control, common ground, and the sensor's rated 3.3 V supply. The relay is rated 5 V: use a rated 5 V supply and a verified 3.3 V-safe control interface. Do not assume successful undervoltage operation is reliable. GPIO15 is a strapping pin; verify startup/reset does not energize contacts. Use a hardware interlock for real installations.
2. Start the backend with Firebase credentials and the IoT token as above. Use a single backend worker for this in-memory control service. Check /health. For the first bench test, use a trusted private LAN and the computer's LAN IPv4 address, not localhost. Allow TCP 8000 on the private network. Do not expose plaintext HTTP or a device token over public networks; public deployment requires verified TLS.
3. In Flutter, sign in, create/select a farm, then register the exact physical ID ARECA_SENSOR_001 (or your chosen unique ID). The backend resolves the farm from the registration; the ESP32 need not send a fake farm ID. The same physical ID must not be registered to multiple accounts.
4. Open hardware/esp32/ArecaSmart_Irrigation.ino in Arduino IDE (save in a sketch folder named ArecaSmart_Irrigation if prompted). Install ESP32 board support and ArduinoJson 7. Copy hardware/esp32/secrets.example.h to secrets.h alongside the sketch, then fill in the Wi-Fi SSID/password, LAN API URL and DEVICE_TOKEN locally. Keep secrets.h ignored by Git. DEVICE_ID is declared in the sketch, not in secrets.h. If Arduino IDE moves the sketch into a named folder, copy secrets.h alongside the .ino file. Select ESP32 Dev Module and the detected COM port, upload, open Serial Monitor at 115200. Expect readings POST and command GET HTTP 200. Sensor calibration is dry=4095, wet=1662; backend auto starts at 30% and stops at 60%, with no default minimum interval and a 30-second run cap. The dry ADC is saturated, and a disconnected sensor may not be detectable.
5. Run Flutter against the same backend (flutter run --dart-define=BACKEND_BASE_URL=http://YOUR_COMPUTER_LAN_IP:8000). The device screen subscribes to Firestore; the IoT panel polls backend status. Check live moisture, manual ON/OFF, automatic mode and emergency stop. Distinguish the requested command from the ESP32's reported relay output; neither proves water flow. Test wet/dry, Wi-Fi loss, backend outage, stale telemetry, reset and runtime cutoff with the pump disconnected. After an automatic maximum-runtime stop, select manual OFF then automatic mode to deliberately rearm, or allow a valid wet reading to reach the stop threshold before the next dry cycle. Manual ON requires explicit confirmation and is safety gated.
6. Only after electrical ratings, startup, contact switching and all safety checks pass, connect the compatible pump through COM/NO and its separate rated DC supply (9 V in this prototype, subject to starting-current capability), with appropriate motor suppression. Supervise all tests. The firmware runtime cap is software-only; blocking network calls can delay it, and it cannot detect welded contacts or actual water flow. Keep a physical disconnect available.

No credentials are committed. The app's Firebase ID token and the ESP32 device token remain separate. Backend commands/settings are still in-memory; do not use this prototype for unattended irrigation.

## Device card weather

Flutter fetches current temperature, relative humidity and current precipitation in mm from the existing farm weather API using the device registration's farm. Weather values are separate from ESP32 telemetry, refresh every 15 minutes while displayed, and remain unavailable if the farm location or API is unavailable. Soil moisture and pump control continue to use ESP32 telemetry. No additional sensors are required.

The default automatic minimum interval is zero minutes (configurable via the settings API). Automatic runtime expiry latches an OFF state until a valid reading reaches the stop threshold or the operator deliberately changes control mode. This prevents repeated automatic restarts under continuously dry readings. Runtime and lockout state are still in memory and reset on backend restart. Supervised bench testing only.

## Relay-only bench testing (motor power physically disconnected)

For prolonged sensor/relay logic demonstrations, stop the backend and set `$env:ARECASMART_BENCH_TEST_MODE = "1"` before starting it. Add `#define ARECA_BENCH_TEST_MODE 1` to local ESP32 secrets.h and upload the updated repository sketch. This explicitly disables the backend and firmware runtime timers for relay-only tests; the minimum interval is zero. Moisture cutoff, sensor validity/freshness, emergency stop and network fail-OFF remain active. The backend setting `maximum_run_seconds: 0` in this mode means no timer, not an immediate stop. Do not connect motor power in bench mode. Before reconnecting motor power, remove the backend variable with `Remove-Item Env:ARECASMART_BENCH_TEST_MODE`, restart the backend, set the firmware flag to 0 and upload it; verify OFF and the 30-second protection. Never use this mode for unattended operation.
