/*
  ArecaSmart ESP32 Irrigation Firmware
  Board: ESP32 DevKit V1 (ESP-WROOM-32)

  Backend-driven automatic/manual irrigation, with fail-OFF behavior.
  Standalone sensor/relay tests reported successful. Network firmware and pump
  safety still require bench tests. GPIO15 is a strapping pin; verify reset OFF.
  Use rated 5V relay supply and safe 3.3V input interface.
*/

#include <WiFi.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <cstring>
#include "secrets.h"

// Exhibition branch defaults to relay-only bench testing. Disconnect motor power.
#ifndef ARECA_BENCH_TEST_MODE
#define ARECA_BENCH_TEST_MODE 1
#endif

// Physical device ID must match the registration in Flutter.
const char* DEVICE_ID = "ARECA_SENSOR_001";

// Farm association is resolved by the registered device in Firestore.

const int SOIL_MOISTURE_PIN = 34;  // ESP32 ADC input-only pin
const int RELAY_PIN = 15; // Tested prototype pin; ESP32 strapping pin.
const bool RELAY_ACTIVE_LOW = true; // Verify your actual relay module.

// Prototype calibration measured in dry and wet soil; dry ADC is saturated.
int ADC_DRY_VALUE = 4095;
int ADC_WET_VALUE = 1662;
const int MAX_SAFE_MOISTURE_PERCENT = 60;

// Timing
const unsigned long SENSOR_INTERVAL_MS = 5000;
const unsigned long UPLOAD_INTERVAL_MS = 5000;
const unsigned long COMMAND_POLL_INTERVAL_MS = 2000;
const unsigned long MAX_COMMAND_AGE_MS = 10000;
const unsigned long MAX_PUMP_RUN_MS = 30000; // Independent local safety cap.

const char* READINGS_PATH = "/api/v1/sensors/readings";
// ----------------------------------------

enum ControlMode { MODE_AUTO, MODE_MANUAL };
ControlMode controlMode = MODE_AUTO;

bool pumpIsOn = false;
bool backendPumpTarget = false;
bool backendEmergencyStop = false;
bool haveFreshBackendCommand = false;
bool localRuntimeLockout = false;
unsigned long lastSuccessfulCommandMs = 0;
unsigned long lastSensorMs = 0;
unsigned long lastUploadMs = 0;
unsigned long lastCommandPollMs = 0;
unsigned long pumpStartedMs = 0;
int latestRawMoisture = 0;
int latestMoisturePercent = -1;

void setPump(bool turnOn) {
  const bool previousState = pumpIsOn;
  pumpIsOn = turnOn;
  if (pumpIsOn && !previousState) pumpStartedMs = millis();

  const int onLevel = RELAY_ACTIVE_LOW ? LOW : HIGH;
  const int offLevel = RELAY_ACTIVE_LOW ? HIGH : LOW;
  digitalWrite(RELAY_PIN, pumpIsOn ? onLevel : offLevel);
  if (previousState != pumpIsOn) Serial.printf("Pump: %s\n", pumpIsOn ? "ON" : "OFF");
}

int readMoisturePercent(int rawValue) {
  if (ADC_DRY_VALUE == ADC_WET_VALUE) return -1;
  long percent = map(rawValue, ADC_DRY_VALUE, ADC_WET_VALUE, 0, 100);
  percent = constrain(percent, 0, 100);
  return static_cast<int>(percent);
}

void readSensor() {
  long total = 0;
  const int sampleCount = 10;
  for (int i = 0; i < sampleCount; i++) {
    total += analogRead(SOIL_MOISTURE_PIN);
    delay(10);
  }

  latestRawMoisture = static_cast<int>(total / sampleCount);
  latestMoisturePercent = readMoisturePercent(latestRawMoisture);
  Serial.printf("Soil ADC: %d | Estimated moisture: %d%%\n",
                latestRawMoisture, latestMoisturePercent);
  Serial.printf("Pump state: %s | GPIO15 state: %d\n", pumpIsOn ? "ON" : "OFF", digitalRead(RELAY_PIN));
}

bool addCommonHeaders(HTTPClient& http) {
  http.addHeader("Content-Type", "application/json");
  if (strlen(DEVICE_TOKEN) > 0 &&
      strcmp(DEVICE_TOKEN, "REPLACE_WITH_DEVICE_TOKEN") != 0) {
    http.addHeader("X-Device-Token", DEVICE_TOKEN);
  }
  return true;
}

void applyControlLogic() {
  // Software runtime cap checked between bounded network requests.
  if (!ARECA_BENCH_TEST_MODE && pumpIsOn && millis() - pumpStartedMs >= MAX_PUMP_RUN_MS) {
    Serial.println("Local maximum runtime reached; forcing pump OFF.");
    localRuntimeLockout = true;
    setPump(false);
    return;
  }

  const bool commandIsStale = !haveFreshBackendCommand ||
      (millis() - lastSuccessfulCommandMs > MAX_COMMAND_AGE_MS);

  // Never use a local fallback to start watering when backend or network is down.
  if (WiFi.status() != WL_CONNECTED || commandIsStale || backendEmergencyStop ||
      latestRawMoisture < 100 || latestMoisturePercent < 0 || latestMoisturePercent > 100) {
    setPump(false);
    return;
  }

  // Enforce a wet-soil cutoff in both modes even during a bench test.
  if (latestMoisturePercent >= MAX_SAFE_MOISTURE_PERCENT) {
    setPump(false);
    return;
  }

  // After the local runtime limit, wait until backend reports OFF before re-arming.
  if (localRuntimeLockout) {
    if (!backendPumpTarget) localRuntimeLockout = false;
    setPump(false);
    return;
  }

  // The backend is authoritative for both auto and manual modes.
  setPump(backendPumpTarget);
}

void uploadReadings() {
  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("Skipping upload: Wi-Fi disconnected.");
    return;
  }

  HTTPClient http;
  http.setConnectTimeout(1500);
  http.setTimeout(1500);
  const String url = String(API_BASE_URL) + READINGS_PATH;
  if (!http.begin(url)) {
    Serial.println("Could not start readings HTTP request.");
    return;
  }

  addCommonHeaders(http);
  JsonDocument doc;
  doc["device_id"] = DEVICE_ID;
  doc["soil_moisture_raw"] = latestRawMoisture;
  doc["soil_moisture_percent"] = latestMoisturePercent;
  doc["pump_on"] = pumpIsOn;
  doc["control_mode"] = (controlMode == MODE_AUTO) ? "auto" : "manual";
  doc["sensor_valid"] = latestMoisturePercent >= 0 && latestRawMoisture >= 100;
  doc["timestamp_ms"] = millis();

  String payload;
  serializeJson(doc, payload);
  const int statusCode = http.POST(payload);
  Serial.printf("Readings upload HTTP status: %d\n", statusCode);
  if (statusCode > 0) Serial.println(http.getString());
  else Serial.printf("Upload error: %s\n", http.errorToString(statusCode).c_str());
  http.end();
}

void pollBackendCommand() {
  if (WiFi.status() != WL_CONNECTED) {
    haveFreshBackendCommand = false;
    setPump(false);
    return;
  }

  HTTPClient http;
  http.setConnectTimeout(1500);
  http.setTimeout(1500);
  const String url = String(API_BASE_URL) + "/api/v1/devices/" +
                     DEVICE_ID + "/command";
  if (!http.begin(url)) {
    haveFreshBackendCommand = false;
    setPump(false);
    return;
  }

  if (strlen(DEVICE_TOKEN) > 0 &&
      strcmp(DEVICE_TOKEN, "REPLACE_WITH_DEVICE_TOKEN") != 0) {
    http.addHeader("X-Device-Token", DEVICE_TOKEN);
  }

  const int statusCode = http.GET();
  if (statusCode == 200) {
    const String response = http.getString();
    JsonDocument doc;
    const DeserializationError error = deserializeJson(doc, response);

    if (!error && doc["pump_on"].is<bool>() && doc["emergency_stop"].is<bool>()) {
      const char* mode = doc["mode"] | "auto";
      controlMode = (strcmp(mode, "manual") == 0) ? MODE_MANUAL : MODE_AUTO;
      backendPumpTarget = doc["pump_on"] | false;
      backendEmergencyStop = doc["emergency_stop"] | false;
      lastSuccessfulCommandMs = millis();
      haveFreshBackendCommand = true;
      if (!backendPumpTarget) localRuntimeLockout = false;

      Serial.printf("Backend mode: %s | pump target: %s | emergency stop: %s\n",
                    mode, backendPumpTarget ? "ON" : "OFF",
                    backendEmergencyStop ? "ACTIVE" : "clear");
    } else {
      haveFreshBackendCommand = false;
      setPump(false);
      Serial.println("Could not parse command JSON; pump OFF.");
    }
  } else if (statusCode > 0) {
    haveFreshBackendCommand = false;
    setPump(false);
    Serial.printf("Command poll HTTP status: %d; pump OFF.\n",
                  statusCode);
  } else {
    haveFreshBackendCommand = false;
    setPump(false);
    Serial.printf("Command poll error: %s\n",
                  http.errorToString(statusCode).c_str());
  }

  http.end();
}

void connectWiFi() {
  if (WiFi.status() == WL_CONNECTED) return;

  // Fail OFF immediately. Reconnection alone does not authorize irrigation.
  haveFreshBackendCommand = false;
  backendPumpTarget = false;
  setPump(false);

  Serial.printf("Connecting to Wi-Fi: %s\n", WIFI_SSID);
  WiFi.mode(WIFI_STA);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);

  const unsigned long start = millis();
  while (WiFi.status() != WL_CONNECTED && millis() - start < 15000) {
    delay(500);
    Serial.print(".");
  }
  Serial.println();

  if (WiFi.status() == WL_CONNECTED) {
    Serial.print("Wi-Fi connected. ESP32 IP: ");
    Serial.println(WiFi.localIP());
  } else {
    Serial.println("Wi-Fi unavailable; pump stays OFF until a fresh backend command arrives.");
  }
}

void setup() {
  Serial.begin(115200);

  // Initialize relay OFF as early as possible.
  const int offLevel = RELAY_ACTIVE_LOW ? HIGH : LOW;
  digitalWrite(RELAY_PIN, offLevel);
  pinMode(RELAY_PIN, OUTPUT);
  pumpIsOn = false;
  setPump(false);
  if (ARECA_BENCH_TEST_MODE) Serial.println("BENCH TEST: runtime timer disabled; disconnect pump power.");

  analogReadResolution(12);
  pinMode(SOIL_MOISTURE_PIN, INPUT);

  Serial.println("\nArecaSmart ESP32 irrigation firmware starting.");
  Serial.println("Network integration requires supervised bench testing.");
  connectWiFi();
  readSensor();

  // Let the first loop attempt a command poll and telemetry upload immediately.
  lastCommandPollMs = millis() - COMMAND_POLL_INTERVAL_MS;
  lastUploadMs = millis() - UPLOAD_INTERVAL_MS;
  applyControlLogic();
}

void loop() {
  const unsigned long now = millis();

  if (now - lastSensorMs >= SENSOR_INTERVAL_MS) {
    lastSensorMs = now;
    readSensor();
  }

  applyControlLogic();
  if (WiFi.status() != WL_CONNECTED &&
      now - lastCommandPollMs >= COMMAND_POLL_INTERVAL_MS) {
    connectWiFi();
  }
  if (now - lastUploadMs >= UPLOAD_INTERVAL_MS) {
    lastUploadMs = now;
    uploadReadings();
    applyControlLogic();
  }
  if (now - lastCommandPollMs >= COMMAND_POLL_INTERVAL_MS) {
    lastCommandPollMs = now;
    pollBackendCommand();
    applyControlLogic();
  }

  // Evaluate safety every loop iteration, not just on scheduled network events.
  applyControlLogic();
  delay(10);
}
