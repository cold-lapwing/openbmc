# SWFW_5S_22: Updated Wiring and Implementation Plan

Date: 8 December 2026

Based on `PROJECT.md` and the wiring notes. Status marks reflect what has
actually been run; the fan itself has not yet been connected to the Pi.

## 1. What changes and why

| Item | Old design | New design | Reason |
|---|---|---|---|
| Fan pin order | 1=12V, 2=GND, 3=PWM, 4=TACH | 1=GND, 2=+12V, 3=TACH, 4=PWM | Corrected to the standard 4-pin layout |
| PWM stage | 74AHCT125 | 2N7000 open drain | Provides the inversion; the 8.6 V was a bad meter (real input idles 3.2 V) |
| Tach stage | PC817 | 47 kΩ pull-up (1N4148 optional) | Tach is open-collector; a plain pull-up is enough, diode optional |
| PWM polarity | Direct | Inverted | The MOSFET inverts |
| Tach counting | GPIO sysfs polling | `gpiomon -f` (falling edges) | Polling misses fast pulses |
| Failsafe | None | 100 % on missing/invalid temperature | Fan must not stop if the sensor fails |

## 2. Fan

Foxconn PV902512PSPF 0D, HP P/N 435452-001. Seller listings give 12 V,
0.4 A. The connector pin order has been checked against a PC header:

| Connector pin | Signal | Colour |
|---|---|---|
| 1 | GND | Black |
| 2 | +12 V | Yellow |
| 3 | TACH | Green |
| 4 | PWM | Blue |

The mapping of colour to signal is still to be confirmed by the Phase 1
tests; the fan ran in a PC, so the pinout itself is trusted.

## 3. Parts

- 2N7000 MOSFET (TO-92: Source, Gate, Drain left-to-right, flat face toward you)
- 1N4148 diode
- 330 Ω resistor
- 47 kΩ resistor (tach pull-up)
- 10 kΩ resistor (gate-to-source)
- 12 V adapter, 1 A or more
- 5 V, 2.5 A or more supply for the Pi
- Multimeter, breadboard, jumpers
- Optional: PC817 + 1 kΩ for the isolated tach fallback

## 4. Wiring

### PWM

```
GPIO18 (pin 12) ──[330 Ω]──┬── Gate        Drain ── Fan PWM (blue)
                           [10 kΩ]
GND ───────────────────────┴── Source
```

The stage inverts: GPIO high → fan PWM pulled low → slower fan. The
controller writes `duty_cycle = (100 − fan %) × 400` for `period = 40000`.
The fan PWM input has its own ~3.2 V pull-up, so no external pull-up is
needed on the drain; with GPIO18 disconnected the fan runs full speed. 0 %
duty does not stop the fan (it idles ~2000 RPM).

### Tach

```
3V3 (pin 17) ──[47 kΩ]──┬── GPIO27 (pin 13)
                        │
                     Fan TACH (green)
```

The tach is open-collector with no internal pull-up (bench: 0.33 V unloaded),
so the 47 kΩ is the pull-up and the node stays ≤ 3.3 V. A series 1N4148 is
optional protection (anode to GPIO, cathode/band to fan); it adds ~0.5 V to the
low level. The controller also enables the GPIO27 internal pull-up.

### Other connections

| From | To |
|---|---|
| 12 V adapter + | Fan +12 V only |
| 12 V adapter − | Fan GND and Pi GND (common bus) |
| 5 V adapter + | Pi micro-USB |
| 5 V adapter − | Common ground bus |
| TMP75 VCC / GND | Pin 1 (3V3) / GND |
| TMP75 SDA / SCL | Pin 3 / pin 5 |
| TMP75 A0, A1, A2 | GND (address 0x48) |
| FTDI TX / RX / GND | Pin 10 / pin 8 / GND (3.3 V logic only) |

## 5. Phases

Phase 2 can run alongside phases 1, 3 and 4.

### Phase 1: Identify fan wires (Pi disconnected) — [x]
- [x] Power off, match colours to connector positions.
- [x] Power only GND and +12 V. Fan spins.
- [x] Measure PWM and TACH to GND. Record: **PWM 3.2 V, TACH 0.33 V**.
- [x] Confirm by driving the Nano (see `fan_test/`): blue drove speed, green
      counted tach, so **blue = PWM, green = TACH**.

The earlier 8.6 V / 6 V readings were a faulty multimeter. The 3.2 V is the
fan's internal pull-up on the PWM input; the 0.33 V is the tach's unloaded
open-collector output, which is why the 47 kΩ pull-up is required.

### Phase 2: TMP75 — [x]
- [x] `modprobe lm75`
- [x] `echo lm75 0x48 > /sys/bus/i2c/devices/i2c-1/new_device`
- [x] `cat /sys/bus/i2c/devices/1-0048/hwmon/hwmon*/temp1_input` → ~25500 mC
- [x] Published over D-Bus by `phosphor-hwmon` as
      `/xyz/openbmc_project/sensors/temperature/tmp75`
      (`Value = 25.5`, `Unit = DegreesC`), auto-started by udev at boot.

**Pass:** reads room temperature in millidegrees and rises when touched. Done;
SDA/SCL were confirmed correct via a clean register read.

### Phase 3: PWM — [~] (software done; MOSFET slow test pending)
- [x] Enable `pwm-bcm2835`; `pwmchip0` at 25 kHz.
- [x] Controller writes inverted duty and was verified with fake temperature.
- [x] Bench (Nano) confirms the fan's PWM input is **non-inverted**: higher duty
      → higher RPM, 0–100% → ~1770–5460 RPM (`fan_test/README.md`).
- [ ] Build the circuit with GPIO18 disconnected; fan runs fast.
- [ ] Connect GPIO18 and confirm the 2N7000 inverter actually slows the fan.

| Fan command | duty_cycle (inverted) |
|---|---|
| 100% | 0 |
| 75% | 10000 |
| 50% | 20000 |
| 25% | 30000 |
| 0% | 40000 |

**Pass:** speed follows the command. Some fans keep a minimum speed at 0%.

### Phase 4: Tach — [~] (software done; fan not attached)
- [x] Bench (Nano) counts the tach at every speed; RPM tracks duty
      (`fan_test/README.md`). Blue = PWM, green = TACH confirmed.
- [ ] With the fan powered and GPIO27 disconnected, check the tach node never
      exceeds 3.3 V (needs the 1N4148 + 47 kΩ clamp; the Nano used 5 V).
- [ ] Connect GPIO27 and detect pulses with `gpiomon -f gpiochip0 27`.
- [ ] If available, check the low level with an oscilloscope. Aim for below
      0.8 V.

**Pass:** pulse rate changes with fan speed.

### Phase 5: Controller — [x]
- [x] Add an `invert` field to `pairs.conf`.
- [x] Count falling edges only: `RPM = falling_edges_per_second × 30`.
- [x] Check the installed `gpiomon` options (it supports `-f`, `-F`, `-n`).
- [x] Command 100% on a missing or invalid temperature (`REAL_MODE=1`).
- [x] Disable the fake ramp in real mode.
- [x] Flag a stall after several zero readings while commanded on.
- [x] Add `MIN_PWM`.

Config format:
```
name:temp:pwm_chip_dir:pwm_number:tach_gpio:setpoint_mC:kp_x100:period_ns:invert
pair0:@xyz.openbmc_project.Hwmon-1.Hwmon1|/xyz/openbmc_project/sensors/temperature/tmp75:/sys/class/pwm/pwmchip0:0:27:30000:500:40000:1
```
`temp` is a sysfs file or a `@<bus>|<object-path>` phosphor-hwmon reference.
`fan_control/test_fan_control.sh` covers the math on the host (7/7 pass),
asserting both the written `duty_cycle` and the printed `PWM=` value.

### Phase 6: Closed loop — [~]
- [x] Use the real TMP75 reading over D-Bus.
- [x] Verified: 25.5 °C, setpoint 24 °C, Kp 6 → PWM 9 %, duty 36400.
- [x] Retuned for a finger-heat demo (no 45 °C source): setpoint 26.5 °C,
      gain 30 %/°C → 0 % at room air, 45 % at 28 °C, 100 % by ~29.5 °C.
- [ ] Warm with a finger and cool again with the **fan attached**; log
      temperature, PWM and RPM in both directions.

**Pass:** PWM and RPM follow temperature in both directions. PWM math is
verified; the RPM half waits on the fan.

### Phase 7: Service — [x]
Installed as two units (sources in `fan_control/systemd/`):

```ini
# fan-hw-init.service (oneshot, RemainAfterExit=yes)
ExecStart=/usr/bin/fan_hw_init.sh

# fan-control.service (Restart=always)
EnvironmentFile=-/etc/fan-control/fan-control.env
ExecStart=/usr/bin/fan_control.sh
ExecStopPost=/bin/sh -c 'echo 0 > /sys/class/pwm/pwmchip0/pwm0/duty_cycle'
```

`fan_hw_init.sh` loads the modules, binds the TMP75, writes the
phosphor-hwmon env file, waits for the D-Bus value, exports `pwm0` at 25 kHz
and sets `duty 0` (full speed) as the safe default.

**Pass:** starts at boot; `systemctl stop` leaves the fan at full speed.
Verified across a cold reboot: all units active with no manual commands.

### Phase 8: phosphor-pid-control — [documented limitation]
- [x] Researched the `swampd` JSON schema (`sensors` + `zones`).
- [x] Confirmed the blocker: swampd reads D-Bus sensors but only writes an
      **hwmon** `pwmN` path. The Pi's PWM is a **cdev**
      (`/sys/class/pwm/pwmchip0/pwm0`) and the stock image has no `pwm-fan`
      hwmon node, so swampd cannot drive this fan.
- [x] Left `phosphor-pid-control/config.json.example` + `README.md` as the
      reference for a platform that does expose `pwm-fan` (invert polarity in
      the device tree; swampd has no invert option).
- [x] `fan-control.service` remains the validated controller.

The D-Bus sensor half is done; only the output half is unavailable.
Multi-pair remains config-only (`pairs.conf`) in the shell controller.

### Phase 9: Image and evidence — [~]
- [x] Yocto layer `meta-swfw/`: `fan-control.bb` + image bbappend.
- [x] Evidence-capture harness `evidence/capture.sh` + `commands.txt`.
- [ ] Flash a fresh card from the layer and verify without manual steps.
- [ ] Capture live temperature, PWM and tach output with the fan attached.

## 6. Acceptance criteria

| Criterion | Phase | Status |
|---|---|---|
| Custom OpenBMC image with services | 9 | Layer written; fresh-card flash pending |
| I2C sensor through a sensor daemon, extensible | 2, 8 | Done via phosphor-hwmon |
| Closed-loop PWM with swappable algorithm | 5, 6, 8 | Done (3 algorithms, D-Bus input) |
| Tach verified against commanded PWM | 4, 6 | Bench-verified; Pi fan attach pending |
| Multiple pairs without core changes | 8 | Supported by `pairs.conf` |
| Live terminal display | 6, 9 | Done (`TEMP`/`PWM`/`TACH` line) |

## 7. Suggestions

**Do these**
1. Change the root password and keep it out of `PROJECT.md` and Git.
   `serial/set_root_password.py` does this without storing the credential.
2. Record a PWM versus RPM table at 10% steps. It is strong evidence for tach
   verification and gives you stall thresholds. **Done** on the bench
   (`fan_test/README.md`); the fan idles ~2000 RPM at 0% duty, so "off" means
   cutting PWM, not duty 0.
3. Set a minimum PWM based on that table (floor ~2000 RPM).
4. Keep the project in Git, including configs and the Yocto layer.

**Worth considering**

5. Use a kernel tach driver or device tree overlay if your kernel supports it.
   It fits `phosphor-pid-control` better than a script.
6. The `pid` algorithm already clamps its integral; tune the clamp.
7. Add hysteresis to `stepwise` so the speed does not flip around a threshold.
8. Add a watchdog for a hung controller. `Restart=always` only handles a
   process that exits.
9. Remove the unused `dtoverlay=pwm` line, since the base device tree already
   provides PWM.

**For the demo**

10. Show four cases: heating, cooling, sensor disconnected and fan stalled.
    Add the failsafe handling before testing the last two.

## 8. Documents to update

- [x] Wiring `README.md`: pin order, both circuits, polarity and RPM notes
- [x] `wiring.svg` / `wiring.png` (old design archived)
- [x] `PROJECT.md` sections 2, 5 and 7
- [x] Remove the root password from `PROJECT.md`
- [x] `fan_control.sh`: inversion, `gpiomon` tach, failsafe, `MIN_PWM`
- [x] `UPDATE_PLAN.md`: mark phases and record the swampd/PWM limitation
- [x] Add `meta-swfw/`, `phosphor-pid-control/`, `evidence/` and the units
