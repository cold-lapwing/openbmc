# Arduino Nano fan bench test

Bench validation of the Foxconn PV902512PSPF (HP 435452-001) 4-pin fan before
it is connected to the Pi Zero 2 W. The Nano drives the fan's PWM input
directly (non-inverting) and counts the tach on INT0, standing in for the Pi's
`pwm-bcm2835` output and `gpiomon` tach counting.

## Wiring

| Fan wire | Pin | Nano |
|----------|-----|------|
| Black | 1 | 12 V supply negative and Arduino GND (common) |
| Yellow | 2 | +12 V |
| Green (TACH) | 3 | D2 (INT0), `INPUT_PULLUP` |
| Blue (PWM) | 4 | D9 (Timer1 OC1A) |

- PWM: Timer1 fast PWM, `TOP = ICR1 = 639` → 16 MHz / 640 = **25 kHz**.
- Tach: falling-edge ISR with a 2 ms noise filter. `RPM = pulses × 30000 / elapsed_ms`
  (2 pulses per revolution).

## Build / upload

```sh
pio run              # compile (single source: ../fan_test.ino)
pio run -t upload    # nanoatmega328new, 115200 baud
```

The board uses the **new** Nano bootloader (115200 baud); `nanoatmega328`
(57600) does not sync. Upload can fail with `not in sync` if the board does not
auto-reset — retry, or tap RESET just before `Uploading...`.

## Measured results (12 V supply, bench ambient)

`sweep.py` result, `PWM=<setpoint>` fed to the sketch:

| PWM set | Reported PWM | RPM |
|---------|--------------|-----|
| 100% | 100% | 5220–5460 |
| 80% | 80% | 5310–6450 |
| 60% | 60% | 5400–6180 |
| 50% | 50% | 4890–5250 |
| 40% | 40% | 4500–4770 |
| 30% | 30% | 4410–4440 |
| 20% | 20% | 3840–4260 |
| 10% | 10% | 3090–3330 |
| 5% | 5% | 2730–2820 |
| 0% | 0% | 1770–2550 |

14 V figure not tested. RPM jitter at 60–80% is the fan hunting between
setpoints plus 1 Hz sampling; the monotonic trend is what matters.

## Conclusions

1. **Fan PWM is non-inverted.** Higher duty at the fan's PWM pin → higher RPM.
   Therefore the final 2N7000 open-drain stage inverts the Pi's signal, and the
   Pi controller must keep `invert = 1` so the effective fan duty matches.
2. **Tach works and wiring is confirmed.** Green on D2 counted at every speed,
   so blue = PWM and green = tach. Meter readings fit: ~3.2 V on the PWM wire is
   the fan's internal pull-up, ~0.33 V on the tach wire is an unloaded
   open-collector output.
3. **The fan does not stop at 0% duty** — it idles at ~2000 RPM. So "off" in
   the closed loop must be "stop supplying PWM" (or drive the line low through
   the inverter), not duty 0. `MIN_PWM` and stall detection should key off the
   ~2000 RPM idle floor, not 0.

## Next hardware checks before the Pi

- Confirm with a multimeter that the tach junction stays **≤ 3.3 V** (a 47 kΩ
  pull-up to 3.3 V is sufficient; the series 1N4148 is optional protection. The
  Nano used 5 V `INPUT_PULLUP`, which is not Pi-safe).
- Confirm the 2N7000 inverter can actually slow the fan (gate from two AA cells
  or a 3.3 V source) — 3.3 V gate must fully enhance the 2N7000.
- Replace/relocate the USB cable if the FTDI keeps re-enumerating; serial drops
  corrupt reads. Close `pio device monitor` before running `sweep.py`.
