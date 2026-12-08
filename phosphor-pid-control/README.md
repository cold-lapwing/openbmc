# phosphor-pid-control (swampd) — reference configuration

`phosphor-pid-control` is the OpenBMC-native closed-loop daemon ("swampd").
This directory holds a reference configuration for the TMP75 + 4-wire fan, but
**it is not the path used on this Pi**. The reason is a driver-level limitation:

- swampd reads sensors from D-Bus (our `phosphor-hwmon` `tmp75` works) **and
  writes fan outputs to an hwmon `pwmN` file**, e.g.
  `/sys/class/hwmon/hwmonN/pwm1` or
  `/sys/devices/.../hwmon/*/pwm1`.
- The Pi's PWM is a **cdev** (`/sys/class/pwm/pwmchip0/pwm0/{period,duty_cycle}`),
  created by `pwm-bcm2835`. swampd does not accept a cdev path.
- There is no `pwm-fan` hwmon device on the stock image, and the image does not
  apply Raspberry Pi `dtoverlay=` entries (the base DTB is used directly).

So on this image the validated architecture is:

```
TMP75 (lm75) --> phosphor-hwmon --> D-Bus sensor
                                         |
                                    fan_control.sh  --> /sys/class/pwm (cdev)
                                         |                  |
                                    (closed loop)      2N7000 -> fan PWM
```

If you later run this on a platform (or an image) that exposes a `pwm-fan`
hwmon node, swampd can take over the loop using `config.json.example`. At that
point disable `fan-control.service` to avoid two controllers fighting.

## Inverted PWM

swampd has no "invert" option. The inverting 2N7000 stage must be compensated
in hardware/DT:

- Preferred: declare the PWM with `PWM_POLARITY_INVERTED` in the `pwm-fan`
  device-tree node, so swampd's larger `pwm1` value means a faster fan.
- Do not rely on `min` > `max`; it is not a documented inversion mechanism.

## Files

- `config.json.example` — a single zone, TMP75 as the thermal input, one fan.
  Adjust the `writePath` to the real hwmon PWM path and tune the PID.
- Install to `/usr/share/swampd/config.json` (or start swampd with `--conf`).
