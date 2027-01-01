# Try the temperature alert in Wokwi

[Open the patient monitor simulation](https://wokwi.com/projects/484642257408919553) and press **Start Simulation**. The ESP32 controls the servo locally. You can try the alert without physical hardware, Wi-Fi credentials, AWS certificates or a cloud account.

## Trigger and clear the alert

1. When the serial monitor shows `PROVISIONING MODE`, leave the input empty. After **two minutes of simulated time**, the board continues offline.
2. Click the DHT22 and set the temperature to **40 °C**. Wait for the next reading. The servo sweeps back and forth and the serial monitor prints `high, motor turning`.
3. Lower the temperature to **39 °C**. The servo keeps moving. Set it to **38 °C** and it stops on the next reading.

The [alert logic](../../firmware/patient-monitor/ServoDemand.h) starts the motor at 40 °C or above and stops it below 39 °C. This gap prevents rapid switching near the threshold.

## How the simulation is wired

The [wiring diagram](diagram.json) uses an ESP32 DevKit V1. Wokwi's DHT22 stands in for the physical DHT11. Both signal pins match the real board.

| Component | Signal | Power | Ground |
| --- | --- | --- | --- |
| DHT22 | SDA → GPIO 4 | 3V3 | GND |
| Servo | PWM → GPIO 5 | VIN (5 V) | GND |

The linked project includes the [patient monitor sketch and headers](../../firmware/patient-monitor/) and a local copy of [CloudAgenticDevice](../../firmware/libraries/CloudAgenticDevice/src/) beside the sketch. Only the simulation uses `DHT dht(DHT_PIN, DHT22);`. Keep the physical board configured for the DHT11.
