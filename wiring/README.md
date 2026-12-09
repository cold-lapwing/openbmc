# Wiring — SWFW_5S_22

Canonical diagram: **`wiring.svg`** (rendered preview `wiring.png`).
The earlier 74AHCT125 + PC817 version is kept for reference as
`wiring_74ahct125_pc817.svg` / `.png`. The root `wiring_1n4148.svg` is the
pre-bench source diagram (series-diode variant); the canonical diagram now
uses a direct 47 kΩ pull-up because the bench showed the tach is
open-collector.

The fan is a Foxconn PV902512PSPF (HP P/N 435452-001), 12 V, ~0.4 A.
Pin order and function were confirmed on the Arduino bench (`fan_test/`):
**1 GND (black), 2 +12 V (yellow), 3 TACH (green), 4 PWM (blue)**.
Measured with the fan powered: **PWM 3.2 V** (its own pull-up), **TACH 0.33 V**
(open collector, no pull-up). An earlier 8.6 V / 6 V reading was a faulty
multimeter.

## Power

- **Two supplies:** 12 V adapter → fan only; 5 V USB adapter (2.5 A+) → Pi
  micro-USB.
- **Common ground:** tie 12 V−, 5 V−, Pi GND, fan GND and FTDI GND together.
  The open-drain PWM stage switches the fan PWM input to the fan's own ground,
  so that reference must be the same node as the Pi's ground.
- Never connect 12 V directly to a Pi GPIO. The measured signal levels are safe
  for 3.3 V logic: PWM idles at ~3.2 V, TACH is open-collector at ~0.33 V
  unloaded.
- Before connecting the Pi, set/measure the 5 V rail with a multimeter.

## PWM — 2N7000 open-drain inverter

```
GPIO18 (pin 12) ──[330 Ω]──┬── Gate
                           │
                        [10 kΩ]      Drain ── fan PWM (blue)
                           │           │
GND ───────────────────────┴───────────┴── Source
```

- 330 Ω series gate resistor; 10 kΩ **only** between Gate and Source.
- Source → common GND, Drain → fan PWM wire.
- The stage **inverts**: GPIO high turns the MOSFET on and pulls the fan PWM
  input low (slower). Software sets `duty_cycle = (100 − fan %) × 400` for a
  40 000 ns period (25 kHz).
- The fan's PWM input has its **own ~3.2 V pull-up**, so the 2N7000 drain needs
  **no external pull-up**; with the Pi disconnected the input idles at 3.2 V and
  the fan runs full speed. The bench test confirmed the fan itself is
  non-inverting (higher duty → higher RPM), so the MOSFET is the only inversion.
- Because the PWM input is 3.3 V logic, a direct GPIO18 connection is
  electrically possible (non-inverting, `invert=0`). The 2N7000 stage is kept
  because it is the validated path and isolates the Pi from the fan input.
- **0 % duty does not stop the fan** — it idles at ~2000 RPM. To actually stop
  it, stop driving PWM (or cut the line); use ~2000 RPM as the idle/stall floor.
- 2N7000 TO-92 leg order (flat face toward you, legs down): **Source, Gate,
  Drain** left to right. Verify against your datasheet.
- A floating gate changes speed when touched — always fit the 10 kΩ.
- The 2N7000 is a marginal 3.3 V switch (Rds(on) is specified at Vgs = 4.5 V).
  It is fine for the tiny current a fan PWM input draws. If the fan never slows,
  check the leg order first, then try a lower-threshold part (2N7002/BSS138).

## TACH — 47 kΩ pull-up (1N4148 optional)

```
3V3 (pin 17) ──[47 kΩ]──┬── GPIO27 (pin 13)
                        │
                     fan TACH (green)
```

- The tach is an **open-collector** output with **no internal pull-up**
  (bench-measured 0.33 V unloaded). The 47 kΩ to 3V3 is therefore mandatory:
  it pulls the line to 3.3 V, and the fan pulls it to ~0 V once per pulse.
- The bench test (Nano `INPUT_PULLUP`, no diode) counted cleanly at every
  speed, so the series diode is **not required**. A direct connection gives a
  full 0–3.3 V swing and the best noise margin.
- The **1N4148 is optional** protection: anode toward the GPIO/47 kΩ and
  cathode (black band) toward the fan. It adds one diode drop to the low level
  (~0.5 V, still under the ~0.8 V input-low threshold) but blocks a
  hypothetical push-pull or higher-voltage tach. Fit it only if you suspect
  that; the measured fan is open-collector.
- There is no external pull-down on GPIO27; the controller enables the SoC
  **internal pull-up** as well (`gpiomon -B pull-up`), because the 47 kΩ alone
  reads marginal on this board. Do not fit a pull-down.
- RPM: 2 pulses per revolution, so `RPM = falling edges per second × 30`.
  Count with `gpiomon -f` (or a kernel driver), not shell polling.

### Optocoupler fallback (if a reviewer requires isolation)

```
fan TACH ──[1 kΩ]── PC817 LED anode; LED cathode → fan GND
PC817 emitter → Pi GND; collector → GPIO27 with 10 kΩ pull-up to 3V3
```

This also works, but needs two supplies' grounds to stay separate, whereas the
direct pull-up version assumes a common ground.

## Pin reference

| Function | Pi pin | BCM GPIO | Notes |
|---|---|---|---|
| Console RX | 10 | GPIO15 | FTDI TX → here |
| Console TX | 8 | GPIO14 | FTDI RX ← here |
| Ground | 6 | — | common ground |
| TMP75 VCC | 1 | 3V3 | sensor power |
| TMP75 SDA | 3 | GPIO2 | I2C1 data |
| TMP75 SCL | 5 | GPIO3 | I2C1 clock |
| 3V3 (tach pull-up) | 17 | 3V3 | 47 kΩ to GPIO27 |
| PWM | 12 | GPIO18 | hardware PWM0, 25 kHz, inverted |
| TACH | 13 | GPIO27 | 47 kΩ pull-up (1N4148 optional), falling edges |

TMP75: A0, A1, A2 → GND (address `0x48`).

## Bring-up order

1. With the Pi disconnected, power the fan from 12 V only and confirm it spins.
   Bench-confirmed levels: **PWM (blue) 3.2 V, TACH (green) 0.33 V**.
2. Identify PWM by briefly pulling each signal to GND through 330 Ω — the one
   that changes speed is PWM. (Bench: blue = PWM, green = TACH.)
3. Build the 2N7000 stage with GPIO18 disconnected; the fan should run full
   speed (gate at 0 V, PWM input idles at 3.2 V).
4. With the 47 kΩ pull-up to 3V3 the tach node cannot exceed 3.3 V; confirm,
   then connect GPIO27 (pin 13).
5. Connect the Pi and verify `RPM` tracks the commanded PWM before closing the
   loop. See `fan_test/README.md` for the reference PWM→RPM table.
