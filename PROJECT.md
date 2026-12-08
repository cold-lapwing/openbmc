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
| Serial console (agent control) | **Done** — FTDI UART console, helper script |
| OpenBMC image analysis | **Done** — boot/rootfs inspected from `.wic` |
| I2C bus + `i2c-dev` | **Done** — `i2c-1` present, module loadable |
| TMP75 sensor | **Not attached yet** — `lm75` driver available |
| PWM output (GPIO18) | **Done** — `pwmchip0`, 25 kHz, verified duty writes |
| Fan interface (2N7000 + 1N4148) | **Designed; partly bench-tested** — wire ID pending |
| Fake-temperature closed loop | **Done** — 3 pluggable algorithms, inversion, failsafe |
| Tach feedback verification | **Pending** — needs wired fan + confirmed PWM wire |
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
- Stock root hash matches the published `0penBmc` default. The running unit's
  password is set locally and is **not** recorded in this repository.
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
`/dev/serial0 → ttyS0`. A udev rule
(`/etc/udev/rules.d/99-ftdi-serial.rules`) gives the user access to
`/dev/ttyUSB0` (VID `0403`). The root password is supplied at run time via
`BMC_PASSWORD` or `--password`; `serial/set_root_password.py` rotates it
without storing credentials in the repo.

`serial_console.py` modes: `list`, `monitor`, `login`, `cmd`, `script`,
`shell`; supports `--json` output and `--log`. Login and command capture use
sentinel-based prompt detection and were validated against the live Pi.

Manual access (no helper):
```sh
python3 -m serial.tools.miniterm /dev/ttyUSB0 115200 --eol CRLF   # quit Ctrl+]
pio device monitor -p /dev/ttyUSB0 -b 115200                      # quit Ctrl+C
```

### 4.2 PWM output
- `pwm-bcm2835` module loaded; persisted via `/etc/modules-load.d/pwm.conf`.
- Base DTB already has `pwm@7e20c000` marked `okay`, with `pwm_pins`
  (GPIO18, function 2) — so no overlay is needed. The `pwm.dtbo` +
  `dtoverlay=pwm` line installed earlier does not apply (this DTB lacks the
  `soc`/`pwm` symbols) and should be removed.
- `/sys/class/pwm/pwmchip0/pwm0`: `period = 40000 ns` (25 kHz).
- The 2N7000 open-drain stage **inverts** the signal, so the firmware writes
  `duty_cycle = (100 − fan %) × 400` (e.g. fan 100 % → duty 0; fan 0 % →
  duty 40000).

### 4.3 Fan controller (generic, pluggable)
Files: `fan_control/fan_control.sh` (deployed as `/usr/bin/fan_control.sh`),
config `/etc/fan-control/pairs.conf`, log `/tmp/fan_control.log`.

Config format — one pair per line, so additional sensor/fan pairs need no
core logic changes:
```
name:temp_file:pwm_chip_dir:pwm_number:tach_gpio:setpoint_mC:kp_x100:period_ns:invert
pair0:/tmp/fake_temp:/sys/class/pwm/pwmchip0:0:17:45000:200:40000:1
```
`invert` is `1` for the 2N7000 stage (GPIO high → fan low).

- **Temperature input:** any file containing millidegrees. Use the real TMP75
  `temp1_input`, or `/tmp/fake_temp` for bench tests.
- **Pluggable algorithms** (select with `ALGORITHM=...`):
  - `proportional` — `PWM% = Kp × (T − setpoint)`, clamped 0–100
  - `stepwise` — 20/50/80/100 % at 40/50/60 °C thresholds
  - `pid` — proportional + integral with per-pair state and an integral clamp
- **Tach measurement:** `gpiomon -f` on `gpiochip0` line 17 counts **falling**
  edges for one second; 2 pulses/rev → `RPM = edges × 30`. Sysfs polling is a
  fallback only.
- **Failsafe:** with `REAL_MODE=1`, a missing or non-numeric temperature
  commands **100 %** (no fake ramp).
- **Minimum PWM:** `MIN_PWM=<percent>` floors the commanded speed.
- **Stall detection:** three consecutive zero-RPM reads while commanded on
  raises a `STALL` flag and forces 100 %.
- **Live display:** `pair0  TEMP=60000 mC  PWM=30%  TACH=0 RPM`.

Verified results with fake temperature (inverted stage):
| Input | Algorithm | Fan PWM | duty_cycle |
|---|---|---|---|
| 40 °C, setpoint 45 °C | proportional | 0 % | 40000 |
| 60 °C, setpoint 45 °C | proportional | 30 % | 28000 |
| 55 °C | stepwise | 80 % | 8000 |
| 50 °C → 55 °C | pid | 10 % → 20 % | 36000 → 32000 |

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

Canonical diagram: **`wiring/wiring.svg`** (preview `wiring/wiring.png`).
Detailed notes and bring-up order: `wiring/README.md`. The earlier
74AHCT125/PC817 version is kept as `wiring/wiring_74ahct125_pc817.svg`.

Fan pin order (checked against a PC header): **1 GND (black), 2 +12 V
(yellow), 3 TACH (green), 4 PWM (blue)**.

- **Power:** two supplies — 12 V adapter → fan; 5 V USB adapter (2.5 A+) →
  Pi micro-USB. All grounds tied together.
- **Console:** FTDI `TX → GPIO15/pin10`, `RX → GPIO14/pin8`, `GND → GND`,
  3V3 unconnected.
- **TMP75:** `VCC → 3V3/pin1`, `GND → GND`, `SDA → GPIO2/pin3`,
  `SCL → GPIO3/pin5`, `A0–A2 → GND` (address `0x48`).
- **Bench-measured (fan powered):** PWM (blue) **3.2 V** — its own pull-up;
  TACH (green) **0.33 V** — open collector, no pull-up. The earlier 8.6 V / 6 V
  readings were a faulty multimeter.
- **PWM:** GPIO18 → 330 Ω → 2N7000 gate; 10 kΩ gate→source; source → GND;
  drain → fan PWM (blue). This **inverts** the PWM; never connect 12 V to a
  GPIO. The fan PWM input pulls itself to ~3.2 V, so the drain needs no
  external pull-up (disconnected = full speed). 0 % duty does **not** stop the
  fan (it idles ~2000 RPM).
- **TACH:** 3V3/pin17 → 47 kΩ → GPIO17/pin11 and fan TACH (green). The tach is
  open-collector with no internal pull-up, so the 47 kΩ is the pull-up and the
  node stays ≤ 3.3 V. A series 1N4148 is **optional** protection only (the bench
  read the tach on a plain pull-up).
- Disable any GPIO17 internal pull-down; the 47 kΩ is the pull-up.
- Optocoupler (PC817) variant is documented as a reviewer fallback.

## 6. Files

| Path | Purpose |
|---|---|
| `PROJECT.md` | This document |
| `UPDATE_PLAN.md` | Nine-phase plan and review suggestions |
| `wiring/wiring.svg`, `wiring.png`, `README.md` | Canonical 2N7000 + direct 47 kΩ pull-up diagram, preview and notes |
| `wiring/wiring_74ahct125_pc817.svg`, `.png` | Previous 74AHCT125/PC817 design, archived |
| `wiring_1n4148.svg` | Pre-bench source diagram (series 1N4148 variant) |
| `serial/serial_console.py` | Agent-friendly serial console driver |
| `serial/set_root_password.py` | Rotate the root password without storing it |
| `serial/enable_uart_on_pi.sh` | Boot-config patcher (Pi or mounted SD card) |
| `serial/README.md` | Serial setup, usage, troubleshooting |
| `serial/thermal_probe.txt` | First probe command set |
| `fan_control/fan_control.sh` | Closed-loop controller (host source) |
| `serial/install_fan_control.txt` | Hex transfer script used to deploy it |
| `serial/setup_pwm.txt` | Hex transfer script used to install `pwm.dtbo` |
| `obmc-phosphor-image-raspberrypi0-2w-64.wic.bz2` | Shipped OpenBMC image |

## 7. Remaining work

1. **Identify the fan wires** with the Pi disconnected: power 12 V + GND,
   measure green and blue, then briefly pull each to GND through 330 Ω. The
   wire that changes speed is PWM.
2. Confirm the 2N7000 can slow the fan (gate driven from a 1.5–3 V source)
   and that the tach junction stays ≤ 3.3 V with a low level < 0.8 V.
3. Attach and instantiate the TMP75: `modprobe lm75`,
   `echo lm75 0x48 > /sys/bus/i2c/devices/i2c-1/new_device`, confirm
   `temp1_input`; persist via systemd/udev.
4. Record a PWM-vs-RPM table at 10 % steps, then set `MIN_PWM` and the stall
   threshold from it.
5. Run the real closed loop with `REAL_MODE=1` and the TMP75 `temp1_input`.
6. Switch from the shell controller to `phosphor-pid-control` (and optionally
   `phosphor-hwmon`) with a JSON config for one pair, then add pairs by
   config only.
7. Add a systemd unit for the controller if the shell version is retained.
8. Put modules, boot settings, services and configs in a Yocto layer, flash a
   fresh card and verify without manual steps.
9. Capture final live terminal output (temperature, PWM, tach) as evidence.

## 8. Quick commands

```sh
# Console (password is never stored)
cd /home/harsh/projects/zoho
export BMC_PASSWORD='...'
python3 serial/serial_console.py login
python3 serial/serial_console.py cmd 'uptime'

# Rotate the root password
BMC_PASSWORD='...' python3 serial/set_root_password.py 'NewStrongPassword'

# Fake temperature → PWM (inverted stage: fan 30% → duty 28000)
python3 serial/serial_console.py cmd 'echo 60000 > /tmp/fake_temp; sleep 3; tail -n 3 /tmp/fan_control.log'

# Alternate algorithms (replace <PID> with the running controller PID)
python3 serial/serial_console.py cmd 'kill <PID>; ALGORITHM=stepwise nohup sh /usr/bin/fan_control.sh > /tmp/fan_stepwise.log 2>&1 &'

# PWM state
python3 serial/serial_console.py cmd 'cat /sys/class/pwm/pwmchip0/pwm0/{period,duty_cycle,enable}'
```
