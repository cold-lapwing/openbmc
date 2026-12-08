# Wiring — SWFW_5S_22

Canonical diagram: **`wiring.svg`** (rendered preview `wiring.png`).
The earlier 74AHCT125 + PC817 version is kept for reference as
`wiring_74ahct125_pc817.svg` / `.png`.

The fan is a Foxconn PV902512PSPF (HP P/N 435452-001), 12 V, ~0.4 A.
Pin order was checked against a PC header: **1 GND (black), 2 +12 V
(yellow), 3 TACH (green), 4 PWM (blue)**.

## Power

- **Two supplies:** 12 V adapter → fan only; 5 V USB adapter (2.5 A+) → Pi
  micro-USB.
- **Common ground:** tie 12 V−, 5 V−, Pi GND, fan GND and FTDI GND together.
  The open-drain PWM stage switches the fan PWM input to the fan's own ground,
  so that reference must be the same node as the Pi's ground.
- Never connect 12 V (or the fan's ~6–9 V signal wires) directly to a Pi GPIO.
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
- 2N7000 TO-92 leg order (flat face toward you, legs down): **Source, Gate,
  Drain** left to right. Verify against your datasheet.
- A floating gate changes speed when touched — always fit the 10 kΩ.
- The 2N7000 is a marginal 3.3 V switch (Rds(on) is specified at Vgs = 4.5 V).
  It is fine for the tiny current a fan PWM input draws. If the fan never slows,
  check the leg order first, then try a lower-threshold part (2N7002/BSS138).

## TACH — 1N4148 + 47 kΩ

```
3V3 (pin 17) ──[47 kΩ]──┬── GPIO17 (pin 11)
                        │
                     anode
                    1N4148
                  cathode / black band
                        │
                     fan TACH (green)
```

- The tach is an open-collector (or push-pull) output that idles high at the
  fan's internal rail (~6 V measured) and pulses low.
- The diode **blocks the high voltage** and only conducts when the fan pulls
  the line low, so GPIO17 never sees more than 3.3 V.
- The **black band (cathode) faces the fan**; the anode faces the GPIO/pull-up.
  Installed backwards, the GPIO sits near 0.6 V and never reads high.
- Disable any GPIO17 **internal pull-down**; the 47 kΩ is the pull-up. An
  internal pull-up is harmless but not required.
- Low level at the GPIO is one diode drop (~0.5 V at the ~55 µA the 47 kΩ
  supplies), below the ~0.8 V input-low threshold. A BAT85/Schottky would give
  more margin (~0.25 V) if you see unreliable edges.
- RPM: 2 pulses per revolution, so `RPM = falling edges per second × 30`.
  Count with `gpiomon -f` (or a kernel driver), not shell polling.

### Optocoupler fallback (if a reviewer requires isolation)

```
fan TACH ──[1 kΩ]── PC817 LED anode; LED cathode → fan GND
PC817 emitter → Pi GND; collector → GPIO17 with 10 kΩ pull-up to 3V3
```

This also works, but needs two supplies' grounds to stay separate, whereas the
diode version assumes a common ground.

## Pin reference

| Function | Pi pin | BCM GPIO | Notes |
|---|---|---|---|
| Console RX | 10 | GPIO15 | FTDI TX → here |
| Console TX | 8 | GPIO14 | FTDI RX ← here |
| Ground | 6 | — | common ground |
| TMP75 VCC | 1 | 3V3 | sensor power |
| TMP75 SDA | 3 | GPIO2 | I2C1 data |
| TMP75 SCL | 5 | GPIO3 | I2C1 clock |
| 3V3 (tach pull-up) | 17 | 3V3 | 47 kΩ to GPIO17 |
| PWM | 12 | GPIO18 | hardware PWM0, 25 kHz, inverted |
| TACH | 11 | GPIO17 | 1N4148 + 47 kΩ, falling edges |

TMP75: A0, A1, A2 → GND (address `0x48`).

## Bring-up order

1. With the Pi disconnected, power the fan from 12 V only and confirm it spins.
2. Measure the green and blue wires to GND; record both. Identify PWM by briefly
   pulling each to GND through 330 Ω — the one that changes speed is PWM.
3. Build the 2N7000 stage with GPIO18 disconnected; the fan should run full
   speed (gate at 0 V).
4. Confirm the tach junction never exceeds 3.3 V, then connect GPIO17.
5. Connect the Pi and verify `RPM` tracks the commanded PWM before closing the
   loop.
