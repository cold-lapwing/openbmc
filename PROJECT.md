# SWFW_5S_22 — Closed-Loop Thermal Control on Raspberry Pi / OpenBMC

## 1. Objective

Design and implement a scalable temperature-based fan control subsystem on
OpenBMC for Raspberry Pi, using I2C temperature sensor(s) and PWM/tach fan
control with a generic, pluggable control algorithm.

Acceptance criteria:
- Custom OpenBMC image for Raspberry Pi with required services.
- I2C temperature sensor integrated via a sensor daemon, extensible to more sensors.
- Closed-loop PWM fan control with a swappable, generic algorithm.
- Fan response verified using tach feedback against commanded PWM.
- Architecture supports multiple sensor/fan pairs without core logic changes.
- Live temperature, PWM and tach displayed on the terminal.

## 2. Current status

| Area | Status |
|---|---|
| Serial console (agent control) | **Done** — FTDI UART console, auto-login helper |
| OpenBMC image analysis | **Done** — boot/rootfs inspected from `.wic` |
| I2C bus + `i2c-dev` | **Done** — `i2c-1` present, module loadable |
| TMP75 sensor | **Not attached yet** — driver `lm75` available |
| PWM output (GPIO18) | **Done** — `pwmchip0`, 25 kHz, verified duty writes |
| Fan + tach hardware | **Not attached yet** — level shifting required (see §5) |
| Fake-temperature closed loop | **Done** — working demo with 3 pluggable algorithms |
| Tach feedback verification | **Pending** — needs wired fan + optocoupler |
| `phosphor-pid-control` integration | **Pending** — daemon runs but has no config/zones |
| Multi-pair scalability | **Done in controller config format**; not yet exercised |

## 3. What was recovered from the shipped image

`obmc-phosphor-image-raspberrypi0-2w-64.wic.bz2` (412 MB unpacked):

- **Boot partition** (FAT, 130 MB, sector 8192): every UART line commented out
  in `config.txt`; `cmdline.txt` had no `console=` (DT supplies
  `stdout-path = serial0:115200n8`). No PWM/fan DT overlays installed.
- **Rootfs** (ext4, sector 278528): `serial-getty@ttyS0.service` enabled;
  `phosphor-pid-control.service` enabled; `phosphor-fan-control`,
  `phosphor-fan-monitor`, `phosphor-fan-presence-tach`, `start_hwmon.sh` +
  udev hook, and dropbear SSH present. Root shell `/bin/sh`.
- Stock root hash matches `0penBmc`; running unit uses `[REDACTED]`.
- Kernel `6.18.33`, OpenBMC styhead, build `20261014174733`,
  machine `raspberrypi0-2w-64`.
- Usable sensor drivers: `lm75` (TMP75), `tmp102`, `tmp117`. No `tmp47` driver.

## 4. Implementation

### 4.1 Serial console
Files: `serial/serial_console.py`, `serial/enable_uart_on_pi.sh`,
`serial/README.md`, `serial/thermal_probe.txt`, `serial/first_boot.log`.

Boot config now contains:
```
enable_uart=1
dtparam=uart0=on
dtparam=i2c_arm=on
console=serial0,115200
```
`/dev/serial0 → ttyS0`; login `root` / `[REDACTED]`. A udev rule
(`/etc/udev/rules.d/99-ftdi-serial.rules`) gives the user access to
`/dev/ttyUSB0` (VID `0403`).

`serial_console.py` modes: `list`, `monitor`, `login`, `cmd`, `script`,
`shell`; supports `--json` output and `--log`. Login and command capture use
D-Bus-free sentinel-based prompt detection and were validated against a
simulated shell and the live Pi.

Manual access (no helper):
```sh
python3 -m serial.tools.miniterm /dev/ttyUSB0 115200 --eol CRLF   # quit Ctrl+]
pio device monitor -p /dev/ttyUSB0 -b 115200                      # quit Ctrl+C
```

### 4.2 PWM output
- `pwm-bcm2835` module loaded; persisted via `/etc/modules-load.d/pwm.conf`.
- Base DTB already has `pwm@7e20c000` marked `okay`, with `pwm_pins`
  (GPIO18, function 2) — so no overlay is actually needed.
- An official `pwm.dtbo` was installed under `/boot/overlays` and
  `dtoverlay=pwm,pin=18,func=2` added to `config.txt`, but the overlay does
  not apply because this custom DTB lacks the `soc`/`pwm` symbols. The base
  DTB covers PWM anyway; harmless to leave in place.
- `/sys/class/pwm/pwmchip0/pwm0`: `period = 40000 ns` (25 kHz),
  `duty_cycle = pwm_percent × 400`, `enable = 1`.

### 4.3 Fan controller (generic, pluggable)
Files: `fan_control/fan_control.sh` (deployed as `/usr/bin/fan_control.sh`),
config `/etc/fan-control/pairs.conf`, log `/tmp/fan_control.log`.

Config format — one pair per line, so additional sensor/fan pairs need no
core logic changes:
```
name:temp_file:pwm_chip_dir:pwm_number:tach_gpio:setpoint_mC:kp_x100:period_ns
pair0:/tmp/fake_temp:/sys/class/pwm/pwmchip0:0:17:45000:200:40000
```

- **Fake temperature input:** `/tmp/fake_temp` in millidegrees; falls back to
  a built-in 35–75 °C ramp if the file is absent.
- **Pluggable algorithms** (select with `ALGORITHM=...`):
  - `proportional` — `PWM% = Kp × (T − setpoint)`, clamped 0–100
  - `stepwise` — 20/50/80/100 % at 40/50/60 °C thresholds
  - `pid` — proportional + integral with per-pair state file
- **Tach measurement:** GPIO sysfs. The gpiochip base is 512, so BCM GPIO17
  is sysfs `gpio529` (computed at runtime). 2 pulses/rev → `RPM = edges × 30`.
- **Live display:** each loop prints
  `pair0  TEMP=60000 mC  PWM=30%  TACH=0 RPM`.

Verified results with fake temperature:
| Input | Algorithm | PWM |
|---|---|---|
| 40 °C, setpoint 45 °C | proportional | 0 % |
| 60 °C, setpoint 45 °C | proportional | 30 % (`duty=12000/40000`) |
| 55 °C | stepwise | 80 % |
| 50 °C → 55 °C | pid | 10 % → 20 % (integral accumulates) |

Controller is currently running in proportional mode at a 45 °C setpoint.

### 4.4 phosphor-pid-control (future integration)
`swampd` is running but has no zones. It searches for config at
`/var/lib/swampd/config.json` then `/usr/share/swampd/config.json`, and
supports CPU-D-Bus configuration via `Pid`, `Pid.Zone`, `Stepwise` schemas.
Its JSON format (`sensors` + `zones`, with `fan`/`temp`/`margin`/`stepwise`
controllers) and external sensor mechanism (Properties.Set on
`xyz.openbmc_project.Hwmon.external`, path `/xyz/openbmc_project/extsensors/…`)
were researched from upstream docs. This is the intended production path
once real sensor/tach hwmon nodes exist.

## 5. Wiring

Full diagram: **`wiring/wiring.svg`** (preview `wiring/wiring.png`, editable
Mermaid + pin table in `wiring/README.md`).

Summary:
- **Power:** two supplies recommended — 12 V adapter → fan; 5 V USB adapter
  (2.5–3 A) → Pi micro-USB. All grounds tied together.
- **Console:** FTDI `TX → GPIO15/pin10`, `RX → GPIO14/pin8`, `GND → GND`,
  3V3 unconnected.
- **TMP75:** `VCC → 3V3`, `GND → GND`, `SDA → GPIO2/pin3`,
  `SCL → GPIO3/pin5`, `A0–A2 → GND` (address 0x48).
- **PWM:** Pi GPIO18 → **74AHCT125** (5 V powered) → fan PWM wire. Never
  connect the fan's ~8.6 V PWM wire directly to the GPIO.
- **TACH:** fan TACH (~6 V, open collector) → 1 kΩ → **PC817** LED → cathode
  to fan GND; opto transistor collector → GPIO17 with 10 kΩ pull-up to 3.3 V,
  emitter → Pi GND.
- If PWM uses an NPN transistor instead of the 74AHCT125, it inverts — change
  `write_pwm` to output `100 - pwm`.

## 6. Files

| Path | Purpose |
|---|---|
| `PROJECT.md` | This document |
| `wiring/wiring.svg`, `wiring.png`, `README.md` | Wiring diagram and pin reference |
| `serial/serial_console.py` | Agent-friendly serial console driver |
| `serial/enable_uart_on_pi.sh` | Boot-config patcher (Pi or mounted SD card) |
| `serial/README.md` | Serial setup, usage, troubleshooting |
| `serial/thermal_probe.txt` | First probe command set |
| `fan_control/fan_control.sh` | Closed-loop controller (host source) |
| `serial/install_fan_control.txt` | Hex transfer script used to deploy it |
| `serial/setup_pwm.txt` | Hex transfer script used to install `pwm.dtbo` |
| `obmc-phosphor-image-raspberrypi0-2w-64.wic.bz2` | Shipped OpenBMC image |

## 7. Remaining work

1. Attach TMP75 and fan with the level shifting from §5.
2. Instantiate the TMP75: `modprobe lm75` and
   `echo lm75 0x48 > /sys/bus/i2c/devices/i2c-1/new_device`; confirm
   `temp1_input`; persist via systemd/udev.
3. Wire tach through the optocoupler and verify RPM tracks PWM.
4. Switch from the shell demo to `phosphor-pid-control` (and optionally
   `phosphor-hwmon`) with a JSON config for one pair, then add pairs by
   config only.
5. Add a systemd unit for the controller if the shell version is retained.
6. Capture final live terminal output (temperature, PWM, tach) as evidence.

## 8. Quick commands

```sh
# Console
cd /home/harsh/projects/zoho
python3 serial/serial_console.py login
python3 serial/serial_console.py cmd 'uptime'

# Fake temperature → PWM
python3 serial/serial_console.py cmd 'echo 60000 > /tmp/fake_temp; sleep 3; tail -n 3 /tmp/fan_control.log'

# Alternate algorithms (replace <PID> with the running controller PID)
python3 serial/serial_console.py cmd 'kill <PID>; ALGORITHM=stepwise nohup sh /usr/bin/fan_control.sh > /tmp/fan_stepwise.log 2>&1 &'

# PWM state
python3 serial/serial_console.py cmd 'cat /sys/class/pwm/pwmchip0/pwm0/{period,duty_cycle,enable}'
```
