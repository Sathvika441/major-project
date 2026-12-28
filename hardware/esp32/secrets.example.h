#pragma once

// Copy this file to secrets.h and fill in local values.
// Never commit secrets.h or real credentials.
const char* WIFI_SSID = "YOUR_WIFI_NAME";
const char* WIFI_PASSWORD = "YOUR_WIFI_PASSWORD";
const char* API_BASE_URL = "http://YOUR_IP:8000";
const char* DEVICE_TOKEN = "YOUR_IOT_API_TOKEN";

// Optional sensors: change 0 to 1 only if the corresponding hardware is connected.
#define ARECA_ENABLE_DHT22 0
#define ARECA_DHT_PIN 27
#define ARECA_ENABLE_RAIN_GAUGE 0
#define ARECA_RAIN_PIN 26
// Uncomment and replace with the actual tipping-bucket gauge calibration (mm/tip).
// #define ARECA_RAIN_MM_PER_TIP 0.2
