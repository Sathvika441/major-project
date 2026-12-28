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
#include <cmath>

// Optional hardware: enable only after wiring and calibration in secrets.h.
#ifndef ARECA_ENABLE_DHT22
#define ARECA_ENABLE_DHT22 0
#endif
#ifndef ARECA_ENABLE_RAIN_GAUGE
#define ARECA_ENABLE_RAIN_GAUGE 0
#endif
#if ARECA_ENABLE_DHT22
#include <DHT.h>
#ifndef ARECA_DHT_PIN
#define ARECA_DHT_PIN 27
#endif
DHT dht(ARECA_DHT_PIN, DHT22);
#endif
#if ARECA_ENABLE_RAIN_GAUGE
#ifndef ARECA_RAIN_PIN
#define ARECA_RAIN_PIN 26
#endif
#ifndef ARECA_RAIN_MM_PER_TIP
#error "Set ARECA_RAIN_MM_PER_TIP to the calibrated gauge specification"
#endif
static_assert(ARECA_RAIN_MM_PER_TIP > 0, "Rain gauge calibration must be positive");
portMUX_TYPE rainMux = portMUX_INITIALIZER_UNLOCKED;
volatile uint32_t rainTips = 0;
volatile uint32_t lastRainTipMs = 0;
void IRAM_ATTR countRainTip() {
  const uint32_t now = millis();
  portENTER_CRITICAL_ISR(&rainMux);
  if (rainTips == 0 || now - lastRainTipMs >= 50) {
    ++rainTips;
    lastRainTipMs = now;
  }
  portEXIT_CRITICAL_ISR(&rainMux);
}
#endif
float latestTemperature = NAN;
float latestHumidity = NAN;

// Physical device ID must match the registration in Flutter.
const char* DEVICE_ID = "ARECA_SENSOR_001";

// Farm association is resolved by the registered device in Firestore.

const int SOIL_MOISTURE_PIN = 34;  // ESP32 ADC input-only pin
const int RELAY_PIN = 15; // Tested prototype pin; ESP32 strapping pin.
const bool RELAY_ACTIVE_LOW = true; // Verify your actual relay module.

// Prototype calibration measured in dry and wet soil; dry ADC is saturated.
int ADC_DRY_VALUE = 4095;
int ADC_WET_VALUE = 1662;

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
  if (turnOn == pumpIsOn) return;

  pumpIsOn = turnOn;
  if (pumpIsOn) pumpStartedMs = millis();

  const int onLevel = RELAY_ACTIVE_LOW ? LOW : HIGH;
  const int offLevel = RELAY_ACTIVE_LOW ? HIGH : LOW;
  digitalWrite(RELAY_PIN, pumpIsOn ? onLevel : offLevel);
  Serial.printf("Pump: %s\n", pumpIsOn ? "ON" : "OFF");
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
#if ARECA_ENABLE_DHT22
  latestTemperature = dht.readTemperature();
  latestHumidity = dht.readHumidity();
  Serial.printf("Temperature: %.1f C | Humidity: %.1f %%\n",
                latestTemperature, latestHumidity);
#endif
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
  if (pumpIsOn && millis() - pumpStartedMs >= MAX_PUMP_RUN_MS) {
    Serial.println("Local maximum runtime reached; forcing pump OFF.");
    localRuntimeLockout = true;
    setPump(false);
    return;
  }

  const bool commandIsStale = !haveFreshBackendCommand ||
      (millis() - lastSuccessfulCommandMs > MAX_COMMAND_AGE_MS);

  // Never use a local fallback to start watering when backend or network is down.
  if (WiFi.status() != WL_CONNECTED || commandIsStale || backendEmergencyStop ||
      latestRawMoisture < 100 || latestMoisturePercent < 0) {
    if (commandIsStale) backendPumpTarget = false;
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
  if (isfinite(latestTemperature) && latestTemperature >= -50 && latestTemperature <= 70)
    doc["temperature_c"] = latestTemperature;
  if (isfinite(latestHumidity) && latestHumidity >= 0 && latestHumidity <= 100)
    doc["humidity_percent"] = latestHumidity;
#if ARECA_ENABLE_RAIN_GAUGE
  // Total measured rain since ESP32 boot, not a weather forecast or rain-plate percentage.
  portENTER_CRITICAL(&rainMux);
  const uint32_t tips = rainTips;
  portEXIT_CRITICAL(&rainMux);
  const double rainMm = tips * static_cast<double>(ARECA_RAIN_MM_PER_TIP);
  if (rainMm <= 2000) doc["rainfall_mm"] = rainMm;
  Serial.printf("Rain since boot: %.2f mm\n", rainMm);
#endif

  String payload;
  serializeJson(doc, payload);
  const int statusCode = http.POST(payload);
  Serial.printf("Readings upload HTTP status: %d\n", statusCode);
  if (statusCode > 0) Serial.println(http.getString());
  else Serial.printf("Upload error: %s\n", http.errorToString(statusCode).c_str());
  http.end();
}

void pollBackendCommand() {
  if (WiFi.status() != WL_CONNECTED) return;

  HTTPClient http;
  http.setConnectTimeout(1500);
  http.setTimeout(1500);
  const String url = String(API_BASE_URL) + "/api/v1/devices/" +
                     DEVICE_ID + "/command";
  if (!http.begin(url)) return;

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

      Serial.printf("Backend mode: %s | pump target: %s | emergency stop: %s\n",
                    mode, backendPumpTarget ? "ON" : "OFF",
                    backendEmergencyStop ? "ACTIVE" : "clear");
    } else {
      Serial.println("Could not parse command JSON; previous command will expire.");
    }
  } else if (statusCode > 0) {
    Serial.printf("Command poll HTTP status: %d; previous command will expire.\n",
                  statusCode);
  } else {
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

  analogReadResolution(12);
  pinMode(SOIL_MOISTURE_PIN, INPUT);
#if ARECA_ENABLE_DHT22
  dht.begin();
#endif
#if ARECA_ENABLE_RAIN_GAUGE
  pinMode(ARECA_RAIN_PIN, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(ARECA_RAIN_PIN), countRainTip, FALLING);
#endif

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
