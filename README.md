# SWFW_5S_22 — OpenBMC thermal control

Closed-loop, temperature-driven PWM fan control on a Raspberry Pi Zero 2 W
running OpenBMC, with a TMP75 I2C sensor and a 4-pin PWM/tach fan.

- **`PROJECT.md`** — objectives, current status, implementation, wiring summary.
- **`UPDATE_PLAN.md`** — nine-phase bring-up plan and review suggestions.
- **`wiring/`** — canonical 2N7000/1N4148 wiring diagram, preview and notes.
- **`serial/`** — headless serial-console helper, UART setup, password rotation.
- **`fan_control/`** — the shell controller source.

Start with `PROJECT.md`.
