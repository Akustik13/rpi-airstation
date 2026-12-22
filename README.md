# RPi Zero AirStation v6

Changes:
- Cursor is visible; app no longer hides pointer.
- New tabbed menu: General, Sensors, Time, Touch.
- Touch calibration item launches `xinput_calibrator` outside the app.
- Sensor tech page: address, status, last read, last error.
- Time settings: network/NTP mode or manual date/time.
- Temperature source mapping remains selectable: BMP280, SCD41 or AHT10.
- Manual restart buttons for SCD41/SPS30 and re-init all.

Optional sensors (v7.20, found automatically, no extra libraries):

| Sensor | Bus | Wiring to the Raspberry Pi header |
|---|---|---|
| AHT10 / AHT20 | I2C, 0x38 | VIN → 3.3 V (pin 1), GND, SDA → GPIO2 (pin 3), SCL → GPIO3 (pin 5) |
| MH-Z19C | UART 9600 | Vin → 5 V (pin 2), GND (pin 6), Tx → GPIO15/RXD (pin 10), Rx → GPIO14/TXD (pin 8) |

MH-Z19C needs the GPIO UART once: Menu → Sensors → "Увімкнути UART", then reboot
(same as `raspi-config` → Serial Port: login shell No, hardware Yes). Check: `python3 mhz19.py`.

Recommended install path:

```bash
rm -rf /home/pi/AirStation
cp -r rpi_zero_airstation_v6 /home/pi/AirStation
cd /home/pi/AirStation
bash install.sh
python3 run.py --fullscreen
```

Touch calibration:

Menu -> Touch -> Calibrate touch

The app stops itself, launches `xinput_calibrator`, saves output into:

```text
/home/pi/airstation_logs/touch_calibration_YYYYMMDD_HHMMSS.txt
```

Copy the `Calibration` block into:

```text
/etc/X11/xorg.conf.d/99-calibration.conf
```

Then reboot.

The Elegoo 3.5 TFT manual says calibration is done with `DISPLAY=:0.0 xinput_calibrator`, then the calibration data is written to `/etc/X11/xorg.conf.d/99-calibration.conf` and Raspberry Pi is rebooted.
