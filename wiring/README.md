# Wiring diagram — SWFW_5S_22

Open `wiring.svg` in a browser for the full diagram. The editable Mermaid source is below.

## Power and signal rules

- **Two supplies:** 12 V adapter → fan; 5 V USB adapter → Pi micro-USB.
- **Common ground:** tie 12 V−, 5 V−, Pi GND, fan GND, and FTDI GND together.
- **Never** connect fan PWM (~8.6 V) or TACH (~6 V) directly to a Pi GPIO (3.3 V max).
- Set the 5 V rail with a **multimeter** before connecting the Pi. Add a 2 A fuse + 5.6 V TVS crowbar.

## Mermaid diagram

```mermaid
flowchart TD
    A12P["12V adapter<br/>+12V"] -->|red| F1["Fan pin1 +12V"]
    A12G["12V adapter<br/>GND"] --- GND(("COMMON GND"))
    B5["5V USB adapter<br/>2.5-3A"] -->|micro-USB| PI["Pi Zero 2 W"]
    B5G["5V adapter GND"] --- GND
    F2["Fan pin2 GND"] --- GND

    FTDI["FTDI USB-TTL"] -->|TX| RX["Pi GPIO15 / pin10"]
    FTDI -->|RX| TX["Pi GPIO14 / pin8"]
    FTDI --- GND

    TMP["TMP75 0x48"] -->|VCC| P1["Pi 3V3 pin1"]
    TMP -->|SDA| P3["Pi GPIO2 pin3"]
    TMP -->|SCL| P5["Pi GPIO3 pin5"]
    TMP --- GND

    P12["Pi GPIO18 pin12"] -->|3.3V PWM| LS["74AHCT125<br/>3.3V to 5V"]
    LS -->|5V PWM| F3["Fan pin3 PWM"]
    PI5["Pi 5V"] -.->|power| LS
    LS --- GND

    F4["Fan pin4 TACH ~6V"] -->|1k| OPTO["PC817 LED<br/>cathode to fan GND"]
    OPTO -->|collector| P11["Pi GPIO17 pin11<br/>10k pull-up to 3V3"]
    OPTO ---|emitter| GND
```

## Pin reference

| Function | Pi pin | BCM GPIO | Notes |
|---|---|---|---|
| Console RX | 10 | GPIO15 | FTDI TX → here |
| Console TX | 8 | GPIO14 | FTDI RX ← here |
| Ground | 6 | — | common ground |
| TMP75 VCC | 1 | 3V3 | sensor power |
| TMP75 SDA | 3 | GPIO2 | I2C1 data |
| TMP75 SCL | 5 | GPIO3 | I2C1 clock |
| PWM | 12 | GPIO18 | hardware PWM0, 25 kHz |
| TACH | 11 | GPIO17 | via optocoupler, 10k pull-up to 3V3 |

## Notes

- Fan tach is open-collector; the optocoupler shifts ~6 V (or 12 V) pulses down to 3.3 V.
- If you use a **74AHCT125**, PWM polarity is unchanged. If you use an NPN transistor instead, it inverts — tell me and I'll change `write_pwm` to output `100 - pwm`.
- RPM calculation: 2 tach pulses per revolution → `RPM = edge_count × 30`.
- Controller config: `/etc/fan-control/pairs.conf`; log: `/tmp/fan_control.log`.
