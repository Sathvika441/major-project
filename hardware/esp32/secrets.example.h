#pragma once

// Copy this file to secrets.h and fill in local values.
// Never commit secrets.h or real credentials.
const char* WIFI_SSID = "YOUR_WIFI_NAME";
const char* WIFI_PASSWORD = "YOUR_WIFI_PASSWORD";
const char* API_BASE_URL = "http://YOUR_IP:8000";
const char* DEVICE_TOKEN = "YOUR_IOT_API_TOKEN";

// Optional relay-only bench mode: disconnect motor power before enabling.
// Set to 1 only for testing; restore 0 before reconnecting the motor.
#define ARECA_BENCH_TEST_MODE 0
