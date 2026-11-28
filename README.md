# ESP32_WATERING_APP

Automatic plant watering with an ESP32, a soil moisture sensor and a relay-driven pump, controlled from a Flutter phone app.

## Project layout

- `firmware/plant_watering/` – ESP32 Arduino sketch
- `plant_watering_app/` – Flutter app (Android / iOS)

## Hardware

| Part | ESP32 pin |
| --- | --- |
| Soil moisture sensor (analog out) | GPIO 34 |
| Relay (pump) | GPIO 27 (active LOW) |
| DHT11 (air temperature / humidity) | GPIO 18 |
| DS18B20 (soil temperature, 4.7kΩ pull-up to 3.3V) | GPIO 4 |
| LCD 16x2 I2C (address 0x27 or 0x3F, auto-detected) | SDA GPIO 21, SCL GPIO 22 |

Libraries: `LiquidCrystal I2C`, `DHT sensor library`, `Adafruit Unified Sensor`, `OneWire`, `DallasTemperature`.

Calibrate `DRY_READING` and `WET_READING` in the sketch for your sensor.

## Firmware

Upload `firmware/plant_watering/plant_watering.ino` with the Arduino IDE (ESP32 board package).
The ESP32 starts a Wi-Fi access point:

- SSID: `Plant-Watering`
- Password: `123456789`
- Address: `http://192.168.4.1`

Automatic mode waters when moisture drops below the threshold (35% by default, adjustable from the app). A cycle stops once moisture is 10% above the threshold or after the 10 s safety limit. Then it waits 60 s before watering again; it also waits 60 s after the ESP32 starts. **Water now** runs for the manual duration (1–10 s, default 3 s). The threshold, the duration and the auto setting are saved in flash.

The ESP32 keeps its last 40 events: watering cycles, low/OK moisture, a pump safety limit (a full cycle that does not wet the soil), restarts with their reset reason, sensors that stop responding, and setting changes. The app reads them for its Logs and Notifications pages.

### JSON API

| Method | Path | Description |
| --- | --- | --- |
| GET | `/api/status` | Moisture, climate, pump, auto, threshold, duration, safety limits, `lastEventId` |
| GET | `/api/logs?after=<id>` | Event log entries newer than `<id>` |
| POST | `/api/pump/on` | Manual watering for the set duration |
| POST | `/api/pump/off` | Stop the pump |
| POST | `/api/auto?enabled=1` or `0` | Turn automatic watering on or off |
| POST | `/api/threshold?value=<5-95>` | Set the automatic watering threshold (%) |
| POST | `/api/duration?ms=<1000-10000>` | Set the manual watering duration |

## Flutter app

```
cd plant_watering_app
flutter run
```

1. Connect the phone to the `Plant-Watering` Wi-Fi.
2. Turn off mobile data if the app says it cannot reach the ESP32 (Android may route traffic over mobile data because the access point has no internet).
3. Open the app. Use the flask icon for **demo mode** to try it without the ESP32.
