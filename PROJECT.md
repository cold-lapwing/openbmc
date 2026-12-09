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
| TMP75 sensor | **Done** — attached at `0x48`, reads ~25.5 °C, published via phosphor-hwmon |
| PWM output (GPIO18) | **Done** — `pwmchip0`, 25 kHz, verified duty writes |
| Fan interface (2N7000 + 1N4148) | **Designed; partly bench-tested** — wire ID pending |
| Fake-temperature closed loop | **Done** — 3 pluggable algorithms, inversion, failsafe |
| Real-temperature closed loop | **Done** — D-Bus TMP75 → PWM, finger-range tuned (26.5 °C / 30 %/°C) |
| Tach feedback verification | **Pending** — fan not attached; tach/stall coded and bench-validated |
| Systemd services | **Done** — `fan-hw-init` + `fan-control`, enabled, reboot-verified |
| `phosphor-hwmon` integration | **Done** — udev auto-start, D-Bus sensor `.../temperature/tmp75` |
| `phosphor-pid-control` integration | **Documented limitation** — needs hwmon `pwmN`; Pi exposes cdev PWM |
| Multi-pair scalability | **Done in controller config format**; not yet exercised |
| Yocto layer | **Done** — `meta-swfw/` recipe + image bbappend |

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
- `pwm-bcm2835` module loaded. The image has no `systemd-modules-load`, so
  `/etc/modules-load.d` is ignored; `fan_hw_init.sh` modprobes it at boot.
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
config `/etc/fan-control/pairs.conf`. Under systemd the per-cycle output goes to
the journal (`journalctl -u fan-control`); a legacy `/tmp/fan_control.log`
redirect is no longer used.

Config format — one pair per line, so additional sensor/fan pairs need no
core logic changes:
```
name:temp:pwm_chip_dir:pwm_number:tach_gpio:setpoint_mC:kp_x100:period_ns:invert
pair0:@xyz.openbmc_project.Hwmon-1.Hwmon1|/xyz/openbmc_project/sensors/temperature/tmp75:/sys/class/pwm/pwmchip0:0:27:26500:3000:40000:1
```
`temp` is either a sysfs file containing millidegrees, or a phosphor-hwmon
D-Bus reference `@<bus>|<object-path>` read with `busctl`. `invert` is `1` for
the 2N7000 stage (GPIO high → fan low).

- **Temperature input:** `/run/fan/temp0` (a stable symlink to the lm75 hwmon),
  the D-Bus sensor above, or `/tmp/fake_temp` for bench tests.
- **Pluggable algorithms** (select with `ALGORITHM=...`):
  - `proportional` — `PWM% = Kp × (T − setpoint)`, clamped 0–100
  - `stepwise` — 20/50/80/100 % at 40/50/60 °C thresholds
  - `pid` — proportional + integral with per-pair state and an integral clamp
- **Tach measurement:** `gpiomon -f` on `gpiochip0` line 17 counts **falling**
  edges for one second; 2 pulses/rev → `RPM = edges × 30`. Sysfs polling is a
  fallback only.
- **Failsafe:** with `REAL_MODE=1`, a missing or non-numeric temperature
  commands **100 %** (no fake ramp).
- **Minimum PWM:** `MIN_PWM=<percent>` floors the effective/reported speed.
- **Stall detection:** three consecutive zero-RPM reads while commanded on
  raises a `STALL` flag and forces 100 %. It runs only when `TACH_ENABLE=1`;
  with the tach disabled a zero reading means "not wired", not "stalled".
- **Bench switches:** `TACH_ENABLE=0`, `STALL_DETECT=0`, `FAN_ONCE=1` (one pass).
- **Live display:** `pair0  TEMP=25500 mC  PWM=9%  TACH=0 RPM`.

All shell functions now use `local` so `write_pwm`/`setup_pwm` no longer clobber
the loop's `pwm` (a bug that made the displayed PWM show the post-inversion
duty). The host test suite (`fan_control/test_fan_control.sh`) asserts both the
written `duty_cycle` and the printed `PWM=` value.

Verified results (inverted stage, 25 kHz):
| Input | Algorithm | Fan PWM | duty_cycle |
|---|---|---|---|
| 60 °C fake, setpoint 45 °C, Kp 2 | proportional | 30 % | 28000 |
| 55 °C fake | stepwise | 80 % | 8000 |
| 50 °C fake → 55 °C | pid | 10 % → 20 % | 36000 → 32000 |
| missing temp, real mode | failsafe | 100 % | 0 |
| **25.5 °C real TMP75, setpoint 24 °C, Kp 6** | proportional | **9 %** | **36400** |

`fan_control/test_fan_control.sh` covers all of these on the host (7/7 pass).

#### Finger-heat demo tuning (no 45 °C source)
The room air reading is ~25.5 °C, so the default pair is tuned for a finger
placed directly on the TMP75 instead of a 45 °C target: setpoint **26.5 °C**,
gain **30 %/°C** (`26500:3000`). The controller was run against fake inputs to
confirm the curve:

| Sensor | Commanded PWM | duty_cycle (inverted) |
|---|---|---|
| 25.5 °C (room) | 0 % | 40000 |
| 27.0 °C | 15 % | 34000 |
| 28.0 °C | 45 % | 22000 |
| 29.0 °C | 75 % | 10000 |
| ≥ 29.5 °C | 100 % | 0 |

So the fan idles at room temperature and ramps to full speed as the finger
warms the sensor (skin contact typically reaches 30–33 °C). If the response
saturates too early or stays too quiet, edit only the last two numeric fields
in `/etc/fan-control/pairs.conf`:
- too sensitive: raise `setpoint_mC` (e.g. `27500`) or lower `kp_x100` (`2000`);
- not enough movement: lower `setpoint_mC` (`26000`) or raise `kp_x100` (`4000`).

For the original 45 °C target, restore `45000:200` (5 %/°C). No code change is
needed; `systemctl restart fan-control` reloads the config.

**Running the finger demo**
1. Check idle: `journalctl -u fan-control -n 1` shows `TEMP=26000 mC PWM=0%`.
2. Watch live (serial shell or SSH): `journalctl -f -u fan-control.service`.
3. Press a finger on the TMP75: the logged `TEMP` climbs and `PWM` steps
   through 15 → 45 → 75 → 100 %; the fan becomes clearly audible.
4. Release: `TEMP` decays over tens of seconds and `PWM` returns to 0 %.

If the speed hunts around the setpoint once the fan moves air over the sensor,
lower `kp_x100` (e.g. `2000`) or raise `setpoint_mC` slightly.

### 4.4 phosphor-hwmon sensor integration (done)
The TMP75 is bound as `lm75` at `i2c-1 0x48` and published on D-Bus by the
stock `phosphor-hwmon` daemon:

- udev rule `70-hwmon.rules` → `/usr/bin/start_hwmon.sh` →
  `xyz.openbmc_project.Hwmon@<escaped-devpath>.service` (`Restart=on-failure`).
- Per-device env file:
  `/etc/default/obmc/hwmon/devices/platform/soc/3f804000.i2c/i2c-1/1-0048.conf`
  containing `HW_SENSOR_ID=1`, `INTERVAL=1000000`, `LABEL_temp1=tmp75`.
- Published object:
  - bus `xyz.openbmc_project.Hwmon-1.Hwmon1`
  - path `/xyz/openbmc_project/sensors/temperature/tmp75`
  - `xyz.openbmc_project.Sensor.Value.Value = d 25.5`
  - `Unit = xyz.openbmc_project.Sensor.Value.Unit.DegreesC`,
    `OperationalStatus.Functional = true`
- The sensor is **not** started by hand: once the device is bound and the env
  file exists, udev starts the daemon and systemd supervises it. `fan_hw_init.sh`
  writes the env file and re-triggers the unit for the current boot.

### 4.5 systemd services (done, reboot-verified)
- `fan-hw-init.service` (oneshot, `RemainAfterExit=yes`) runs
  `/usr/bin/fan_hw_init.sh`: modprobes `i2c-dev`, `pwm-bcm2835`, `lm75`; binds
  `0x48`; writes the phosphor-hwmon env file; triggers and waits for the D-Bus
  sensor; exports `pwm0` at 25 kHz; links `/run/fan/temp0`.
- `fan-control.service` (`Restart=always`) runs `/usr/bin/fan_control.sh` with
  `/etc/fan-control/fan-control.env` (`REAL_MODE=1`, proportional, 1 s loop,
  `TACH_ENABLE=0`/`STALL_DETECT=0` until the fan is wired).
- Both are enabled. After a cold reboot the boot log showed `fan-hw-init`
  active, `phosphor-hwmon` active, `fan-control` active, and
  `TEMP=25500 mC  PWM=0 %` with no manual commands.

### 4.6 Yocto layer (done)
`meta-swfw/` adds the package and enables the units:

```
meta-swfw/conf/layer.conf
meta-swfw/recipes-apps/fan-control/fan-control.bb
meta-swfw/recipes-core/images/obmc-phosphor-image.bbappend
```

The recipe pulls the scripts/units directly from `fan_control/` (no copies),
installs the units, env, pairs config and the phosphor-hwmon device file, and
auto-enables both services. It recommends `phosphor-hwmon`, `i2c-tools` and
`libgpiod-tools` and depends on the three kernel modules.

### 4.7 phosphor-pid-control (swampd) — documented limitation
`swampd` can read our phosphor-hwmon sensor over D-Bus, but it only writes fan
outputs to an **hwmon** `pwmN` path. The Pi's PWM is a **cdev**
(`/sys/class/pwm/pwmchip0/pwm0/...`), and the stock image has no `pwm-fan`
hwmon node (its base DTB ignores `dtoverlay=`). Therefore swampd cannot drive
this fan as-is; `fan-control.service` is the validated path. A reference
`phosphor-pid-control/config.json.example` and explanation are included for a
platform that exposes a `pwm-fan` hwmon (with inverted PWM polarity handled in
the device tree, since swampd has no invert option).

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
  `SCL → GPIO3/pin5`, `A0–A2 → GND` (address `0x48`). Attached and verified:
  `i2cdetect` shows `48`, the driver reports the stock `Thyst=75 °C`/`Tos=80 °C`
  defaults, and readings are stable. SDA/SCL were initially suspected swapped,
  but a clean register read (≈25.5 °C, valid config) confirmed correct wiring.
- **Bench-measured (fan powered):** PWM (blue) **3.2 V** — its own pull-up;
  TACH (green) **0.33 V** — open collector, no pull-up. The earlier 8.6 V / 6 V
  readings were a faulty multimeter.
- **PWM:** GPIO18 → 330 Ω → 2N7000 gate; 10 kΩ gate→source; source → GND;
  drain → fan PWM (blue). This **inverts** the PWM; never connect 12 V to a
  GPIO. The fan PWM input pulls itself to ~3.2 V, so the drain needs no
  external pull-up (disconnected = full speed). 0 % duty does **not** stop the
  fan (it idles ~2000 RPM).
- **TACH:** 3V3/pin17 → 47 kΩ → GPIO27/pin13 and fan TACH (green). The tach is
  open-collector with no internal pull-up, so the 47 kΩ is the pull-up and the
  node stays ≤ 3.3 V. A series 1N4148 is **optional** protection only (the bench
  read the tach on a plain pull-up).
- `read_rpm()` enables the SoC's **internal pull-up** as well (`gpiomon -B
  pull-up`); the external 47 kΩ alone reads marginal on this board.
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
| `fan_control/fan_hw_init.sh` | Boot bring-up: modules, TMP75, phosphor-hwmon, PWM, temp link |
| `fan_control/pairs.conf` | Default pair config (D-Bus TMP75 input) |
| `fan_control/phosphor-hwmon.conf` | Per-device `HW_SENSOR_ID`/`LABEL_temp1` env file |
| `fan_control/systemd/fan-hw-init.service` | Oneshot bring-up unit |
| `fan_control/systemd/fan-control.service` | Controller daemon unit |
| `fan_control/systemd/fan-control.env` | Controller environment (tach/stall off until wired) |
| `fan_control/test_fan_control.sh` | Host test suite (duty + printed PWM) |
| `meta-swfw/` | Yocto layer: recipe + image bbappend |
| `phosphor-pid-control/` | swampd reference config + limitation notes |
| `evidence/capture.sh`, `commands.txt` | Serial evidence capture harness |
| `evidence/evidence-20261208-195231.json` | Baseline capture: services, D-Bus sensor, PWM, env, logs |
| `serial/install_fan_control.txt` | Hex transfer script used to deploy the controller |
| `serial/install_fan_hw_init.txt` | Hex transfer script for the bring-up script |
| `serial/install_services.txt` | Hex transfer + enablement for units/configs |
| `serial/setup_pwm.txt` | Legacy overlay cleanup (base DTB already provides PWM) |
| `obmc-phosphor-image-raspberrypi0-2w-64.wic.bz2` | Shipped OpenBMC image |

## 7. Remaining work

Software items are complete and either host-tested or reboot-verified. The
remaining work is hardware-gated:

1. **Attach the fan** and confirm the 2N7000 stage slows it (gate driven from
   the Pi; verify tach junction ≤ 3.3 V, low level < 0.8 V). Tach/stall are
   already coded; bench-validated with the Nano.
2. **Run the real loop with the fan**: confirm `TACH` > 0, record PWM-vs-RPM at
   10 % steps, then tune setpoint, `Kp`, `MIN_PWM` and the stall threshold.
3. **Capture live evidence** once the fan runs:
   `BMC_PASSWORD=... ./evidence/capture.sh` (writes `evidence/evidence-*.json`).
4. **Flash the Yocto-built image** to a fresh card and verify
   `fan-hw-init`/`fan-control`/`phosphor-hwmon` come up with no manual steps.
5. *(Optional)* If a `pwm-fan` hwmon node is ever available (device-tree
   overlay or a different board), switch to `phosphor-pid-control` using
   `phosphor-pid-control/config.json.example` and disable `fan-control`.

Already done this session: root password rotated (not in repo), TMP75 attached
and published via phosphor-hwmon, controller scoping/MIN_PWM bugs fixed, systemd
services installed and reboot-verified, Yocto layer written, evidence harness
added.

## 8. Quick commands

```sh
# Console (password is never stored)
cd /home/harsh/projects/zoho
export BMC_PASSWORD='...'
python3 serial/serial_console.py login
python3 serial/serial_console.py cmd 'uptime'

# Rotate the root password
BMC_PASSWORD='...' python3 serial/set_root_password.py 'NewStrongPassword'

# Services + live sensor
python3 serial/serial_console.py cmd 'systemctl is-active fan-hw-init fan-control'
python3 serial/serial_console.py cmd 'busctl get-property xyz.openbmc_project.Hwmon-1.Hwmon1 /xyz/openbmc_project/sensors/temperature/tmp75 xyz.openbmc_project.Sensor.Value Value'
python3 serial/serial_console.py cmd 'journalctl -u fan-control -n 3 --no-pager'

# Host controller tests (inversion, algorithms, failsafe, MIN_PWM)
sh fan_control/test_fan_control.sh

# Evidence bundle over serial
BMC_PASSWORD='...' ./evidence/capture.sh

# PWM state
python3 serial/serial_console.py cmd 'cat /sys/class/pwm/pwmchip0/pwm0/period /sys/class/pwm/pwmchip0/pwm0/duty_cycle /sys/class/pwm/pwmchip0/pwm0/enable'
```
