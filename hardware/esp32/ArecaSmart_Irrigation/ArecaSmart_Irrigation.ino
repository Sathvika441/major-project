
/*
  ArecaSmart ESP32 Irrigation Firmware
  Board: ESP32 DevKit V1 (ESP-WROOM-32)

  Features:
  - Soil moisture monitoring
  - Render backend integration
  - Device token authentication
  - Automatic and manual irrigation
  - Active-low relay control
  - Emergency stop protection
  - Wi-Fi and backend failure protection
  - Maximum pump runtime protection
*/

#include <WiFi.h>
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <cstring>
#include "secrets.h"

// ========================================
// DEVICE CONFIGURATION
// ========================================

const char* DEVICE_ID = "ARECA_SENSOR_001";

const int SOIL_MOISTURE_PIN = 34;
const int RELAY_PIN = 15;

const bool RELAY_ACTIVE_LOW = true;

// Soil moisture calibration
int ADC_DRY_VALUE = 4095;
int ADC_WET_VALUE = 1662;

// Moisture safety cutoff
const int MAX_SAFE_MOISTURE_PERCENT = 60;

// Timing configuration
const unsigned long SENSOR_INTERVAL_MS = 5000;
const unsigned long UPLOAD_INTERVAL_MS = 5000;
const unsigned long COMMAND_POLL_INTERVAL_MS = 2000;
const unsigned long MAX_COMMAND_AGE_MS = 10000;
const unsigned long MAX_PUMP_RUN_MS = 30000;

const char* READINGS_PATH = "/api/v1/sensors/readings";

// ========================================
// CONTROL VARIABLES
// ========================================

enum ControlMode {
  MODE_AUTO,
  MODE_MANUAL
};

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

// ========================================
// PUMP CONTROL
// ========================================

void setPump(bool turnOn) {

  const bool previousState = pumpIsOn;

  const int onLevel =
      RELAY_ACTIVE_LOW ? LOW : HIGH;

  const int offLevel =
      RELAY_ACTIVE_LOW ? HIGH : LOW;

  digitalWrite(
      RELAY_PIN,
      turnOn ? onLevel : offLevel
  );

  pumpIsOn = turnOn;

  if (pumpIsOn && !previousState) {
    pumpStartedMs = millis();
  }

  if (previousState != pumpIsOn) {
    Serial.printf(
        "Pump: %s\n",
        pumpIsOn ? "ON" : "OFF"
    );
  }
}

// ========================================
// SOIL MOISTURE CALCULATION
// ========================================

int readMoisturePercent(int rawValue) {

  if (ADC_DRY_VALUE == ADC_WET_VALUE) {
    return -1;
  }

  long percent = map(
      rawValue,
      ADC_DRY_VALUE,
      ADC_WET_VALUE,
      0,
      100
  );

  percent = constrain(percent, 0, 100);

  return static_cast<int>(percent);
}

// ========================================
// READ SOIL MOISTURE SENSOR
// ========================================

void readSensor() {

  long total = 0;
  const int sampleCount = 10;

  for (int i = 0; i < sampleCount; i++) {
    total += analogRead(SOIL_MOISTURE_PIN);
    delay(10);
  }

  latestRawMoisture =
      static_cast<int>(total / sampleCount);

  latestMoisturePercent =
      readMoisturePercent(latestRawMoisture);

  Serial.printf(
      "Soil ADC: %d | Estimated moisture: %d%%\n",
      latestRawMoisture,
      latestMoisturePercent
  );

  Serial.printf(
      "Pump state: %s | GPIO15 state: %d\n",
      pumpIsOn ? "ON" : "OFF",
      digitalRead(RELAY_PIN)
  );
}

// ========================================
// HTTP HEADERS - UPDATED
// ========================================

void addCommonHeaders(HTTPClient& http) {

  http.addHeader(
      "Content-Type",
      "application/json"
  );

  http.addHeader(
      "X-Device-Token",
      DEVICE_TOKEN
  );
}

// ========================================
// IRRIGATION CONTROL AND SAFETY LOGIC
// ========================================

void applyControlLogic() {

  // Maximum continuous runtime protection
  if (pumpIsOn &&
      millis() - pumpStartedMs >= MAX_PUMP_RUN_MS) {

    Serial.println(
        "Maximum runtime reached. Pump OFF."
    );

    localRuntimeLockout = true;

    setPump(false);
    return;
  }

  // Validate sensor readings
  if (latestRawMoisture < 100 ||
      latestMoisturePercent < 0 ||
      latestMoisturePercent > 100) {

    setPump(false);
    return;
  }

  // Independent moisture safety cutoff
  if (latestMoisturePercent >=
      MAX_SAFE_MOISTURE_PERCENT) {

    if (pumpIsOn ||
        (backendPumpTarget && !localRuntimeLockout)) {

      Serial.printf(
          "Safety cutoff: Moisture %d%% >= %d%%. Pump OFF.\n",
          latestMoisturePercent,
          MAX_SAFE_MOISTURE_PERCENT
      );
    }

    if (backendPumpTarget) {
      localRuntimeLockout = true;
    }

    setPump(false);
    return;
  }

  // Check whether backend command is stale
  const bool commandIsStale =
      !haveFreshBackendCommand ||
      (millis() - lastSuccessfulCommandMs >
       MAX_COMMAND_AGE_MS);

  // Network and emergency stop protection
  if (WiFi.status() != WL_CONNECTED ||
      commandIsStale ||
      backendEmergencyStop) {

    setPump(false);
    return;
  }

  // Wait for backend OFF command before rearming
  if (localRuntimeLockout) {

    if (!backendPumpTarget) {

      localRuntimeLockout = false;

      Serial.println(
          "Safety lockout cleared. Pump remains OFF."
      );
    }

    setPump(false);
    return;
  }

  // Follow backend command
  setPump(backendPumpTarget);
}

// ========================================
// UPLOAD SENSOR READINGS
// ========================================

void uploadReadings() {

  if (WiFi.status() != WL_CONNECTED) {

    Serial.println(
        "Skipping upload: Wi-Fi disconnected."
    );

    setPump(false);
    return;
  }

  HTTPClient http;

  http.setConnectTimeout(1500);
  http.setTimeout(1500);

  const String url =
      String(API_BASE_URL) + READINGS_PATH;

  Serial.println("Upload URL: " + url);

  if (!http.begin(url)) {

    Serial.println(
        "Could not start readings HTTP request."
    );

    return;
  }

  // Send device authentication header
  addCommonHeaders(http);

  JsonDocument doc;

  doc["device_id"] = DEVICE_ID;

  doc["soil_moisture_raw"] =
      latestRawMoisture;

  doc["soil_moisture_percent"] =
      latestMoisturePercent;

  doc["pump_on"] = pumpIsOn;

  doc["control_mode"] =
      (controlMode == MODE_AUTO)
          ? "auto"
          : "manual";

  doc["sensor_valid"] =
      latestMoisturePercent >= 0 &&
      latestMoisturePercent <= 100 &&
      latestRawMoisture >= 100;

  doc["timestamp_ms"] = millis();

  String payload;

  serializeJson(doc, payload);

  const int statusCode = http.POST(payload);

  Serial.printf(
      "Readings upload HTTP status: %d\n",
      statusCode
  );

  // Authentication error handling
  if (statusCode == 401 || statusCode == 403) {

    haveFreshBackendCommand = false;

    setPump(false);

    Serial.println(
        "Authentication failed: check DEVICE_TOKEN in secrets.h."
    );
  }

  if (statusCode > 0) {

    Serial.println(http.getString());

  } else {

    Serial.printf(
        "Upload error: %s\n",
        http.errorToString(statusCode).c_str()
    );
  }

  http.end();
}

// ========================================
// POLL BACKEND COMMAND
// ========================================

void pollBackendCommand() {

  if (WiFi.status() != WL_CONNECTED) {

    haveFreshBackendCommand = false;
    setPump(false);
    return;
  }

  HTTPClient http;

  http.setConnectTimeout(1500);
  http.setTimeout(1500);

  const String url =
      String(API_BASE_URL) +
      "/api/v1/devices/" +
      DEVICE_ID +
      "/command";

  Serial.println("Command URL: " + url);

  if (!http.begin(url)) {

    haveFreshBackendCommand = false;

    setPump(false);

    Serial.println(
        "Could not start command HTTP request."
    );

    return;
  }

  // Use the same authentication header
  // as the sensor upload request.
  addCommonHeaders(http);

  const int statusCode = http.GET();

  Serial.printf(
      "Command poll HTTP status: %d\n",
      statusCode
  );

  if (statusCode == 200) {

    const String response =
        http.getString();

    JsonDocument doc;

    const DeserializationError error =
        deserializeJson(doc, response);

    if (!error &&
        doc["pump_on"].is<bool>() &&
        doc["emergency_stop"].is<bool>()) {

      const char* mode =
          doc["mode"] | "auto";

      controlMode =
          (strcmp(mode, "manual") == 0)
              ? MODE_MANUAL
              : MODE_AUTO;

      backendPumpTarget =
          doc["pump_on"] | false;

      backendEmergencyStop =
          doc["emergency_stop"] | false;

      lastSuccessfulCommandMs = millis();

      haveFreshBackendCommand = true;

      // Clear existing lockout only after
      // receiving a valid backend OFF command.
      if (!backendPumpTarget &&
          localRuntimeLockout) {

        localRuntimeLockout = false;

        Serial.println(
            "Backend OFF acknowledged. Lockout cleared."
        );
      }

      Serial.printf(
          "Backend mode: %s | Pump target: %s | Emergency stop: %s\n",
          mode,
          backendPumpTarget ? "ON" : "OFF",
          backendEmergencyStop ? "ACTIVE" : "clear"
      );

      const char* reason =
          doc["reason"] | "";

      Serial.print("Backend reason: ");
      Serial.println(reason);

    } else {

      Serial.println(
          "Invalid backend command. Pump forced OFF."
      );

      haveFreshBackendCommand = false;

      setPump(false);
    }

  } else {

    // Force OFF on unsuccessful polling
    haveFreshBackendCommand = false;

    setPump(false);

    if (statusCode == 401 ||
        statusCode == 403) {

      Serial.println(
          "Authentication failed: verify DEVICE_TOKEN."
      );
    }

    if (statusCode > 0) {

      Serial.printf(
          "Command poll HTTP status: %d. Pump OFF.\n",
          statusCode
      );

      Serial.println(http.getString());

    } else {

      Serial.printf(
          "Command poll error: %s\n",
          http.errorToString(statusCode).c_str()
      );
    }
  }

  http.end();

  applyControlLogic();
}

// ========================================
// CONNECT TO WI-FI
// ========================================

void connectWiFi() {

  if (WiFi.status() == WL_CONNECTED) {
    return;
  }

  // Never run the pump during reconnection
  haveFreshBackendCommand = false;

  setPump(false);

  Serial.printf(
      "Connecting to Wi-Fi: %s\n",
      WIFI_SSID
  );

  WiFi.mode(WIFI_STA);

  WiFi.begin(
      WIFI_SSID,
      WIFI_PASSWORD
  );

  const unsigned long start = millis();

  while (WiFi.status() != WL_CONNECTED &&
         millis() - start < 15000) {

    setPump(false);

    delay(500);

    Serial.print(".");
  }

  Serial.println();

  if (WiFi.status() == WL_CONNECTED) {

    Serial.print(
        "Wi-Fi connected. ESP32 IP: "
    );

    Serial.println(WiFi.localIP());

  } else {

    Serial.println(
        "Wi-Fi unavailable. Pump remains OFF."
    );
  }

  setPump(false);
}

// ========================================
// ESP32 SETUP
// ========================================

void setup() {

  // Initialize relay OFF
  const int offLevel =
      RELAY_ACTIVE_LOW ? HIGH : LOW;

  digitalWrite(RELAY_PIN, offLevel);

  pinMode(RELAY_PIN, OUTPUT);

  pumpIsOn = false;

  setPump(false);

  Serial.begin(115200);

  Serial.println();

  Serial.println(
      "======================================"
  );

  Serial.println(
      "ArecaSmart ESP32 Irrigation System"
  );

  Serial.println(
      "======================================"
  );

  // Configuration debugging
  Serial.print("Device token length: ");
  Serial.println(strlen(DEVICE_TOKEN));

  Serial.print("Backend URL: ");
  Serial.println(API_BASE_URL);

  Serial.print("Device ID: ");
  Serial.println(DEVICE_ID);

  // Validate the token configuration
  if (strlen(DEVICE_TOKEN) == 0 ||
      strcmp(
          DEVICE_TOKEN,
          "REPLACE_WITH_DEVICE_TOKEN"
      ) == 0 ||
      strcmp(
          DEVICE_TOKEN,
          "YOUR_IOT_API_TOKEN"
      ) == 0 ||
      strcmp(
          DEVICE_TOKEN,
          "YOUR_ACTUAL_RENDER_TOKEN"
      ) == 0) {

    Serial.println(
        "ERROR: Device token is missing or invalid."
    );

    Serial.println(
        "Set the actual Render token in secrets.h."
    );

    while (true) {
      setPump(false);
      delay(1000);
    }
  }

  Serial.println("Device token configured.");
  Serial.println("Relay initialized: OFF");

  Serial.printf(
      "GPIO15 state: %d\n",
      digitalRead(RELAY_PIN)
  );

  Serial.printf(
      "Moisture safety cutoff: %d%%\n",
      MAX_SAFE_MOISTURE_PERCENT
  );

  // Initialize soil moisture sensor
  analogReadResolution(12);

  pinMode(SOIL_MOISTURE_PIN, INPUT);

  readSensor();

  applyControlLogic();

  connectWiFi();

  readSensor();

  applyControlLogic();

  lastSensorMs = millis();

  // Attempt upload and polling immediately
  lastCommandPollMs =
      millis() - COMMAND_POLL_INTERVAL_MS;

  lastUploadMs =
      millis() - UPLOAD_INTERVAL_MS;
}

// ========================================
// MAIN LOOP
// ========================================

void loop() {

  // Read soil moisture every 5 seconds
  if (millis() - lastSensorMs >=
      SENSOR_INTERVAL_MS) {

    lastSensorMs = millis();

    readSensor();
  }

  // Always enforce pump safety
  applyControlLogic();

  // Reconnect Wi-Fi when disconnected
  if (WiFi.status() != WL_CONNECTED &&
      millis() - lastCommandPollMs >=
          COMMAND_POLL_INTERVAL_MS) {

    lastCommandPollMs = millis();

    connectWiFi();

    readSensor();

    lastSensorMs = millis();

    applyControlLogic();
  }

  // Upload sensor readings every 5 seconds
  if (millis() - lastUploadMs >=
      UPLOAD_INTERVAL_MS) {

    lastUploadMs = millis();

    uploadReadings();

    applyControlLogic();
  }

  // Poll backend commands every 2 seconds
  if (millis() - lastCommandPollMs >=
      COMMAND_POLL_INTERVAL_MS) {

    lastCommandPollMs = millis();

    pollBackendCommand();

    applyControlLogic();
  }

  // Continuously enforce relay safety
  applyControlLogic();

  delay(10);
}
