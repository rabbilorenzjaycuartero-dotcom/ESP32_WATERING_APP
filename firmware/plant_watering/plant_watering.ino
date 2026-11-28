#include <Arduino.h>
#include <WiFi.h>
#include <WebServer.h>
#include <Wire.h>
#include <Preferences.h>
#include <LiquidCrystal_I2C.h>
#include <DHT.h>
#include <OneWire.h>
#include <DallasTemperature.h>

const uint8_t SOIL_PIN = 34;
const uint8_t RELAY_PIN = 27;
const uint8_t DHT_PIN = 18;      // DHT11 air temperature / humidity
const uint8_t DS18B20_PIN = 4;   // DS18B20 soil temperature (4.7k pull-up to 3.3V)
const uint8_t LCD_SDA = 21;
const uint8_t LCD_SCL = 22;
const uint8_t RELAY_ON = LOW;
const uint8_t RELAY_OFF = HIGH;

const int DRY_READING = 3150;  // calibrated: sensor dry in air
const int WET_READING = 1420;  // calibrated: sensor in water
const unsigned long SAMPLE_INTERVAL_MS = 2000UL;
const unsigned long MAX_WATER_TIME_MS = 10000UL;       // safety limit for every watering cycle
const unsigned long WATER_COOLDOWN_MS = 60000UL;       // pause after each cycle (also after boot)
const unsigned long READING_LOG_INTERVAL_MS = 300000UL; // moisture snapshot in the log every 5 min
const uint8_t AUTO_STOP_MARGIN = 10;  // auto cycle stops early once moisture is this far above threshold
const uint8_t OK_HYSTERESIS = 3;      // moisture must rise this far above threshold to count as OK again
const uint8_t MIN_RISE_PERCENT = 3;   // auto cycle that hits the limit with less rise than this = no water?

WebServer server(80);
Preferences prefs;
DHT dht(DHT_PIN, DHT11);
OneWire oneWire(DS18B20_PIN);
DallasTemperature soilTempSensor(&oneWire);
LiquidCrystal_I2C *lcd = nullptr;

// Settings changed from the app (saved in flash so they survive restarts).
bool automaticMode = true;
uint8_t thresholdPercent = 35;
unsigned long manualDurationMs = 3000;

bool pumpRunning = false;
bool pumpIsAuto = false;
unsigned long pumpRunLimitMs = MAX_WATER_TIME_MS;
int moistureAtPumpStart = 0;
int moisturePercent = 0;
int rawReading = 0;
float airTempC = NAN;
float humidity = NAN;
float soilTempC = NAN;
uint8_t lcdPage = 0;
unsigned long pumpStartedAt = 0;
unsigned long lastWaterFinishedAt = 0;
unsigned long lastSampleAt = 0;
unsigned long httpRequestCount = 0;

void updateLcd();

// ---------- Event log (read by the app's Logs and Notifications pages) ----------

enum EventCat : uint8_t { CAT_MOISTURE, CAT_WATERING, CAT_SYSTEM };
const char *const CAT_NAMES[] = {"moisture", "watering", "system"};

struct Event {
  uint32_t id;
  uint32_t t;  // millis() when it happened
  EventCat cat;
  char kind[12];
  char title[40];
  char detail[72];
};

const uint8_t LOG_SIZE = 40;
Event eventLog[LOG_SIZE];
uint32_t nextEventId = 1;

// Declared before the first function because the Arduino builder puts its
// generated prototypes there.
struct SensorHealth {
  const char *name;
  int8_t state;  // -1 unknown, 0 failing, 1 ok
  uint8_t fails;
};
enum StopReason { STOP_TIME, STOP_WET, STOP_USER };

void logEvent(EventCat cat, const char *kind, const char *title, const char *detail) {
  Event &e = eventLog[(nextEventId - 1) % LOG_SIZE];
  e.id = nextEventId++;
  e.t = millis();
  e.cat = cat;
  strlcpy(e.kind, kind, sizeof e.kind);
  strlcpy(e.title, title, sizeof e.title);
  strlcpy(e.detail, detail, sizeof e.detail);
  Serial.printf("[Log] %s | %s\n", title, detail);
}

const char *resetReasonText(esp_reset_reason_t r) {
  switch (r) {
    case ESP_RST_POWERON: return "power on";
    case ESP_RST_EXT: return "reset button";
    case ESP_RST_SW: return "software restart";
    case ESP_RST_PANIC: return "crash";
    case ESP_RST_INT_WDT:
    case ESP_RST_TASK_WDT:
    case ESP_RST_WDT: return "watchdog";
    case ESP_RST_BROWNOUT: return "brownout (power dipped)";
    default: return "other";
  }
}

// ---------- Sensors ----------

int readMoisturePercent() {
  long total = 0;
  for (uint8_t i = 0; i < 10; ++i) {
    total += analogRead(SOIL_PIN);
    delay(3);
  }
  rawReading = total / 10;
  return constrain(map(rawReading, DRY_READING, WET_READING, 0, 100), 0, 100);
}

// Logs a sensor going missing (after 3 failed reads in a row) or coming back.
SensorHealth dhtHealth = {"DHT11", -1, 0};
SensorHealth ds18b20Health = {"DS18B20", -1, 0};

void trackSensor(SensorHealth &s, bool ok) {
  if (ok) s.fails = 0;
  else if (s.fails < 255) ++s.fails;
  const int8_t next = ok ? 1 : (s.fails >= 3 ? 0 : s.state);
  if (next == s.state || next == -1) return;
  const bool wasUnknown = s.state == -1;
  s.state = next;
  if (wasUnknown && next == 1) return;  // working from the start: nothing to report
  char title[40], detail[72];
  snprintf(title, sizeof title, ok ? "%s working again" : "%s not responding", s.name);
  snprintf(detail, sizeof detail, ok ? "Readings are back" : "No readings. Check its wiring");
  logEvent(CAT_SYSTEM, ok ? "sensor_ok" : "sensor", title, detail);
}

void readClimate() {
  airTempC = dht.readTemperature();
  humidity = dht.readHumidity();
  trackSensor(dhtHealth, !isnan(airTempC) && !isnan(humidity));

  // Non-blocking DS18B20: read the previous conversion, then start the next one.
  const float t = soilTempSensor.getTempCByIndex(0);
  soilTempC = (t == DEVICE_DISCONNECTED_C || t == 85.0f) ? NAN : t;
  soilTempSensor.requestTemperatures();
  trackSensor(ds18b20Health, !isnan(soilTempC));
}

// Logs when moisture drops below the threshold and when it recovers.
void trackMoisture() {
  static int8_t low = -1;  // -1 unknown, 0 OK, 1 low
  int8_t state = low;
  if (moisturePercent < thresholdPercent) state = 1;
  else if (low != 1 || moisturePercent >= thresholdPercent + OK_HYSTERESIS) state = 0;
  if (state == low) return;
  low = state;
  char title[40], detail[72];
  snprintf(title, sizeof title, "Soil moisture: %d%% - %s", moisturePercent, low ? "Low" : "OK");
  snprintf(detail, sizeof detail, "%s the %d%% watering threshold", low ? "Below" : "Above", thresholdPercent);
  logEvent(CAT_MOISTURE, low ? "low" : "ok", title, detail);
}

// ---------- Pump ----------

void startPump(bool automatic) {
  if (pumpRunning) return;
  pumpIsAuto = automatic;
  pumpRunLimitMs = automatic ? MAX_WATER_TIME_MS : min(manualDurationMs, MAX_WATER_TIME_MS);
  moistureAtPumpStart = moisturePercent;
  digitalWrite(RELAY_PIN, RELAY_ON);
  pumpRunning = true;
  pumpStartedAt = millis();
  char title[40], detail[72];
  snprintf(title, sizeof title, "%s watering started", automatic ? "Automatic" : "Manual");
  snprintf(detail, sizeof detail, "Pump ON, moisture %d%%, up to %.1f s", moisturePercent, pumpRunLimitMs / 1000.0);
  logEvent(CAT_WATERING, "water_start", title, detail);
  updateLcd();
}

void stopPump(StopReason reason) {
  digitalWrite(RELAY_PIN, RELAY_OFF);
  if (!pumpRunning) return;
  const unsigned long ran = millis() - pumpStartedAt;
  pumpRunning = false;
  lastWaterFinishedAt = millis();

  char title[40], detail[72];
  if (reason == STOP_USER) {
    snprintf(detail, sizeof detail, "Stopped from app after %.1f s", ran / 1000.0);
    logEvent(CAT_WATERING, "water_stop", "Watering stopped", detail);
  } else if (pumpIsAuto && reason == STOP_TIME && moisturePercent < moistureAtPumpStart + MIN_RISE_PERCENT) {
    // Full-length cycle but the soil did not get wetter: tank empty or pump not pumping.
    snprintf(detail, sizeof detail, "Ran %.1f s, moisture still %d%%. Check water and pump", ran / 1000.0, moisturePercent);
    logEvent(CAT_WATERING, "safety", "Pump safety limit reached", detail);
  } else {
    snprintf(title, sizeof title, "%s watering completed", pumpIsAuto ? "Automatic" : "Manual");
    snprintf(detail, sizeof detail, "Pump OFF, %.1f s cycle, cooldown %lu s", ran / 1000.0, WATER_COOLDOWN_MS / 1000);
    logEvent(CAT_WATERING, "water_done", title, detail);
  }
  updateLcd();
}

// ---------- Settings ----------

void loadSettings() {
  prefs.begin("plant", false);
  automaticMode = prefs.getBool("auto", true);
  thresholdPercent = prefs.getUChar("thr", 35);
  manualDurationMs = prefs.getULong("dur", 3000);
}

void setAutomatic(bool enabled) {
  if (enabled == automaticMode) return;
  automaticMode = enabled;
  prefs.putBool("auto", enabled);
  char detail[72];
  snprintf(detail, sizeof detail, "Threshold %d%%, checks every %lu s", thresholdPercent, SAMPLE_INTERVAL_MS / 1000);
  logEvent(CAT_SYSTEM, enabled ? "auto_on" : "auto_off",
           enabled ? "Automatic watering enabled" : "Automatic watering disabled", detail);
}

void setThreshold(int value) {
  value = constrain(value, 5, 95);
  if (value == thresholdPercent) return;
  thresholdPercent = value;
  prefs.putUChar("thr", value);
  char title[40];
  snprintf(title, sizeof title, "Threshold set to %d%%", value);
  logEvent(CAT_SYSTEM, "threshold", title, "Automatic watering starts below this");
}

void setDuration(long ms) {
  ms = constrain(ms, 1000L, (long)MAX_WATER_TIME_MS);
  if ((unsigned long)ms == manualDurationMs) return;
  manualDurationMs = ms;
  prefs.putULong("dur", ms);
  char title[40];
  snprintf(title, sizeof title, "Watering duration %.1f s", ms / 1000.0);
  logEvent(CAT_SYSTEM, "duration", title, "Used for manual watering");
}

// ---------- LCD ----------

// The LCD is the only I2C device, so use the first address that answers
// (PCF8574 backpacks are usually 0x27, PCF8574A ones 0x3F, but jumpers can change it).
uint8_t findLcdAddress() {
  for (uint8_t addr = 0x08; addr < 0x78; ++addr) {
    Wire.beginTransmission(addr);
    if (Wire.endTransmission() == 0) return addr;
  }
  return 0;
}

void printLcdLine(uint8_t row, const char *text);

// Looks for the LCD; called at boot and retried from loop() so a display that is
// plugged in or rewired later starts working without a restart.
bool tryInitLcd() {
  if (lcd) return true;
  const uint8_t lcdAddress = findLcdAddress();
  if (!lcdAddress) {
    Serial.println("LCD not found (check SDA=21, SCL=22, VCC, GND)");
    return false;
  }
  lcd = new LiquidCrystal_I2C(lcdAddress, 16, 2);
  lcd->init();
  lcd->backlight();
  printLcdLine(0, "Plant Watering");
  printLcdLine(1, "Starting...");
  Serial.printf("LCD found at 0x%02X\n", lcdAddress);
  return true;
}

void printLcdLine(uint8_t row, const char *text) {
  char padded[17];
  snprintf(padded, sizeof padded, "%-16s", text);
  lcd->setCursor(0, row);
  lcd->print(padded);
}

void updateLcd() {
  if (!lcd) return;
  char line[17];
  snprintf(line, sizeof line, "Soil:%3d%% P:%s", moisturePercent, pumpRunning ? "ON" : "OFF");
  printLcdLine(0, line);

  if (lcdPage == 0) {
    if (isnan(airTempC) || isnan(humidity)) snprintf(line, sizeof line, "Air: -- H: --");
    else snprintf(line, sizeof line, "Air:%.1fC H:%.0f%%", airTempC, humidity);
  } else {
    if (isnan(soilTempC)) snprintf(line, sizeof line, "SoilT: --");
    else snprintf(line, sizeof line, "SoilT:%.1fC", soilTempC);
  }
  printLcdLine(1, line);
}

// ---------- Wi-Fi access point ----------

const char *const AP_SSID = "Plant-Watering";
const char *const AP_PASSWORD = "123456789";
volatile bool apStopped = false;
volatile unsigned long apStartedAt = 0;

bool startAccessPoint() {
  apStartedAt = millis();  // stop events during our own (re)start are expected, not a fault
  WiFi.mode(WIFI_AP);
  if (!WiFi.softAP(AP_SSID, AP_PASSWORD)) return false;
  // Lower transmit power cuts the current peaks that brown out a weak 5V supply;
  // range is still plenty for a phone in the same room.
  WiFi.setTxPower(WIFI_POWER_11dBm);
  return true;
}

// A power dip can leave the ESP32 running with its access point gone, so the
// phone no longer sees "Plant-Watering". Check every 10 s and bring it back.
void checkAccessPoint() {
  static unsigned long lastCheck = 0;
  if (millis() - lastCheck < 10000UL) return;
  lastCheck = millis();
  const bool down = apStopped || !(WiFi.getMode() & WIFI_MODE_AP) || WiFi.softAPIP() == IPAddress(0, 0, 0, 0);
  if (!down) return;
  WiFi.softAPdisconnect(true);
  const bool ok = startAccessPoint();
  apStopped = false;
  logEvent(CAT_SYSTEM, "restart", "Wi-Fi restarted",
           ok ? "Access point was down, started it again" : "Access point failed to restart");
}

// One line a minute on Serial, for diagnosing drops with a laptop attached.
void printHeartbeat() {
  static unsigned long lastBeat = 0;
  if (millis() - lastBeat < 60000UL) return;
  lastBeat = millis();
  Serial.printf("[Heartbeat] up %lus, AP %s, clients %d, app requests %lu, free heap %u\n",
                millis() / 1000, WiFi.softAPIP().toString().c_str(), WiFi.softAPgetStationNum(),
                httpRequestCount, ESP.getFreeHeap());
}

// ---------- Web ----------

void appendValue(String &s, float v) {
  if (isnan(v)) s += F("--");
  else s += String(v, 1);
}

void appendJsonNumber(String &s, float v) {
  if (isnan(v)) s += F("null");
  else s += String(v, 1);
}

// Event texts are plain ASCII written by this sketch; escape quotes/backslashes anyway.
void appendJsonString(String &s, const char *text) {
  s += '"';
  for (const char *p = text; *p; ++p) {
    if (*p == '"' || *p == '\\') s += '\\';
    s += *p;
  }
  s += '"';
}

void handleRoot() {
  String page = F("<!doctype html><html><meta name='viewport' content='width=device-width,initial-scale=1'><title>Plant Watering</title><style>body{font-family:Arial;background:#eef7ee;color:#173b20;margin:24px}.card{background:white;max-width:420px;padding:22px;border-radius:14px;box-shadow:0 2px 10px #b8cbb8}button{padding:12px;margin:5px;border:0;border-radius:8px;background:#287a3d;color:white;font-size:16px}.off{background:#a33}</style><body><div class='card'><h1>Plant Watering</h1><p><b>Soil moisture:</b> ");
  page += moisturePercent;
  page += F("%</p><p><b>Raw reading:</b> ");
  page += rawReading;
  page += F("</p><p><b>Air temperature:</b> ");
  appendValue(page, airTempC);
  page += F(" &deg;C</p><p><b>Humidity:</b> ");
  appendValue(page, humidity);
  page += F(" %</p><p><b>Soil temperature:</b> ");
  appendValue(page, soilTempC);
  page += F(" &deg;C</p><p><b>Pump:</b> ");
  page += pumpRunning ? F("ON") : F("OFF");
  page += F("</p><p><b>Automatic watering:</b> ");
  page += automaticMode ? F("ON") : F("OFF");
  page += F(" (below ");
  page += thresholdPercent;
  page += F("%)</p><a href='/pump/on'><button>Water now</button></a><a href='/pump/off'><button class='off'>Stop pump</button></a><a href='/auto'><button>Toggle automatic mode</button></a><p>Refresh this page for the newest reading.</p></div></body></html>");
  server.send(200, "text/html", page);
}

// JSON status used by the Flutter app.
void sendStatusJson() {
  ++httpRequestCount;
  const unsigned long now = millis();
  unsigned long pumpRemainingMs = 0;
  if (pumpRunning) {
    const unsigned long elapsed = now - pumpStartedAt;
    pumpRemainingMs = elapsed < pumpRunLimitMs ? pumpRunLimitMs - elapsed : 0;
  }
  // Same rule as loop(): auto watering waits a full cooldown after each cycle and after boot.
  unsigned long cooldownRemainingMs = 0;
  if (!pumpRunning) {
    const unsigned long since = now - lastWaterFinishedAt;
    cooldownRemainingMs = since < WATER_COOLDOWN_MS ? WATER_COOLDOWN_MS - since : 0;
  }

  String json = F("{\"moisture\":");
  json += moisturePercent;
  json += F(",\"raw\":");
  json += rawReading;
  json += F(",\"pump\":");
  json += pumpRunning ? F("true") : F("false");
  json += F(",\"pumpAuto\":");
  json += pumpRunning && pumpIsAuto ? F("true") : F("false");
  json += F(",\"auto\":");
  json += automaticMode ? F("true") : F("false");
  json += F(",\"threshold\":");
  json += thresholdPercent;
  json += F(",\"durationMs\":");
  json += manualDurationMs;
  json += F(",\"maxRuntimeMs\":");
  json += MAX_WATER_TIME_MS;
  json += F(",\"cooldownMs\":");
  json += WATER_COOLDOWN_MS;
  json += F(",\"sampleMs\":");
  json += SAMPLE_INTERVAL_MS;
  json += F(",\"autoStopMargin\":");
  json += AUTO_STOP_MARGIN;
  json += F(",\"pumpRemainingMs\":");
  json += pumpRemainingMs;
  json += F(",\"cooldownRemainingMs\":");
  json += cooldownRemainingMs;
  json += F(",\"uptimeMs\":");
  json += now;
  json += F(",\"lastEventId\":");
  json += nextEventId - 1;
  json += F(",\"airTemp\":");
  appendJsonNumber(json, airTempC);
  json += F(",\"humidity\":");
  appendJsonNumber(json, humidity);
  json += F(",\"soilTemp\":");
  appendJsonNumber(json, soilTempC);
  json += F("}");
  server.sendHeader("Access-Control-Allow-Origin", "*");
  server.send(200, "application/json", json);
}

// GET /api/logs?after=<id>: events newer than <id> that are still in the buffer.
void sendLogsJson() {
  ++httpRequestCount;
  const uint32_t after = server.hasArg("after") ? strtoul(server.arg("after").c_str(), nullptr, 10) : 0;
  const uint32_t oldest = nextEventId > LOG_SIZE ? nextEventId - LOG_SIZE : 1;
  String json = F("{\"uptimeMs\":");
  json += millis();
  json += F(",\"events\":[");
  bool first = true;
  for (uint32_t id = max(after + 1, oldest); id < nextEventId; ++id) {
    const Event &e = eventLog[(id - 1) % LOG_SIZE];
    if (!first) json += ',';
    first = false;
    json += F("{\"id\":");
    json += e.id;
    json += F(",\"t\":");
    json += e.t;
    json += F(",\"cat\":\"");
    json += CAT_NAMES[e.cat];
    json += F("\",\"kind\":");
    appendJsonString(json, e.kind);
    json += F(",\"title\":");
    appendJsonString(json, e.title);
    json += F(",\"detail\":");
    appendJsonString(json, e.detail);
    json += '}';
  }
  json += F("]}");
  server.sendHeader("Access-Control-Allow-Origin", "*");
  server.send(200, "application/json", json);
}

void setup() {
  pinMode(RELAY_PIN, OUTPUT);
  digitalWrite(RELAY_PIN, RELAY_OFF);
  analogReadResolution(12);
  Serial.begin(115200);

  loadSettings();
  const esp_reset_reason_t reason = esp_reset_reason();
  const bool badReset = reason == ESP_RST_BROWNOUT || reason == ESP_RST_PANIC ||
                        reason == ESP_RST_INT_WDT || reason == ESP_RST_TASK_WDT || reason == ESP_RST_WDT;
  char detail[72];
  snprintf(detail, sizeof detail, "Reset: %s. Auto %s, threshold %d%%", resetReasonText(reason),
           automaticMode ? "ON" : "OFF", thresholdPercent);
  logEvent(CAT_SYSTEM, badReset ? "restart" : "boot", badReset ? "ESP32 restarted unexpectedly" : "ESP32 started", detail);

  dht.begin();
  soilTempSensor.begin();
  soilTempSensor.setWaitForConversion(false);
  soilTempSensor.requestTemperatures();

  Wire.begin(LCD_SDA, LCD_SCL);
  if (!tryInitLcd()) logEvent(CAT_SYSTEM, "lcd", "LCD not found", "Check SDA=D21, SCL=D22, VCC, GND");

  WiFi.onEvent([](WiFiEvent_t event, WiFiEventInfo_t info) {
    if (event == ARDUINO_EVENT_WIFI_AP_STACONNECTED) {
      Serial.println("[WiFi] phone joined");
    } else if (event == ARDUINO_EVENT_WIFI_AP_STAIPASSIGNED) {
      Serial.print("[WiFi] phone got IP ");
      Serial.println(IPAddress(info.wifi_ap_staipassigned.ip.addr));
    } else if (event == ARDUINO_EVENT_WIFI_AP_STADISCONNECTED) {
      Serial.printf("[WiFi] phone left, reason %d\n", info.wifi_ap_stadisconnected.reason);
    } else if (event == ARDUINO_EVENT_WIFI_AP_STOP) {
      Serial.println("[WiFi] access point stopped");
      if (millis() - apStartedAt > 3000UL) apStopped = true;
    }
  });
  if (startAccessPoint()) {
    Serial.print("WiFi AP 'Plant-Watering' started, IP: ");
    Serial.println(WiFi.softAPIP());
  } else {
    Serial.println("WiFi AP FAILED to start");
  }

  // Browser page
  server.on("/", handleRoot);
  server.on("/pump/on", [](){ startPump(false); server.sendHeader("Location", "/"); server.send(303); });
  server.on("/pump/off", [](){ stopPump(STOP_USER); server.sendHeader("Location", "/"); server.send(303); });
  server.on("/auto", [](){ setAutomatic(!automaticMode); server.sendHeader("Location", "/"); server.send(303); });

  // JSON API for the Flutter app
  server.on("/api/status", HTTP_GET, sendStatusJson);
  server.on("/api/logs", HTTP_GET, sendLogsJson);
  server.on("/api/pump/on", HTTP_POST, [](){ startPump(false); sendStatusJson(); });
  server.on("/api/pump/off", HTTP_POST, [](){ stopPump(STOP_USER); sendStatusJson(); });
  server.on("/api/auto", HTTP_POST, [](){
    setAutomatic(server.hasArg("enabled") ? server.arg("enabled") == "1" : !automaticMode);
    sendStatusJson();
  });
  server.on("/api/threshold", HTTP_POST, [](){
    if (server.hasArg("value")) setThreshold(server.arg("value").toInt());
    sendStatusJson();
  });
  server.on("/api/duration", HTTP_POST, [](){
    if (server.hasArg("ms")) setDuration(server.arg("ms").toInt());
    sendStatusJson();
  });

  server.begin();
  Serial.println("Connect phone to Plant-Watering and open http://192.168.4.1");
}

void loop() {
  server.handleClient();
  checkAccessPoint();
  printHeartbeat();
  const unsigned long now = millis();
  if (pumpRunning && now - pumpStartedAt >= pumpRunLimitMs) stopPump(STOP_TIME);
  if (now - lastSampleAt >= SAMPLE_INTERVAL_MS) {
    lastSampleAt = now;
    moisturePercent = readMoisturePercent();
    readClimate();
    trackMoisture();

    static unsigned long lastReadingLog = 0;
    if (lastReadingLog == 0 || now - lastReadingLog >= READING_LOG_INTERVAL_MS) {
      lastReadingLog = now;
      char title[40], detail[72];
      snprintf(title, sizeof title, "Soil moisture: %d%% - %s", moisturePercent,
               moisturePercent < thresholdPercent ? "Low" : "OK");
      snprintf(detail, sizeof detail, "Raw reading: %d", rawReading);
      logEvent(CAT_MOISTURE, "reading", title, detail);
    }

    // An automatic cycle ends early once the soil is clearly wet again.
    if (pumpRunning && pumpIsAuto && moisturePercent >= thresholdPercent + AUTO_STOP_MARGIN) stopPump(STOP_WET);
    // lastWaterFinishedAt starts at 0, so auto watering also waits one cooldown after boot.
    if (automaticMode && !pumpRunning && now - lastWaterFinishedAt >= WATER_COOLDOWN_MS &&
        moisturePercent < thresholdPercent) {
      startPump(true);
    }

    lcdPage = (lcdPage + 1) % 2;
    static uint8_t lcdRetryTick = 0;
    if (!lcd && ++lcdRetryTick >= 5) {  // every ~10 s while no LCD is found
      lcdRetryTick = 0;
      tryInitLcd();
    }
    updateLcd();

    static int lastClients = -1;
    const int clients = WiFi.softAPgetStationNum();
    if (clients != lastClients) {
      lastClients = clients;
      Serial.printf("WiFi clients connected: %d\n", clients);
    }

    static unsigned long lastCount = 0;
    if (httpRequestCount != lastCount) {
      Serial.printf("[App] %lu requests from app so far\n", httpRequestCount);
      lastCount = httpRequestCount;
    }
  }
}
