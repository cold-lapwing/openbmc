# Serial console for the OpenBMC Raspberry Pi (SWFW_5S_22)

HDMI can't be driven by an agent. This setup gives a text console over the
FTDI USB<->TTL adapter instead, so all remaining work can be done headlessly.

## 1. What I found in the shipped image

Recovered by unpacking `obmc-phosphor-image-raspberrypi0-2w-64.wic.bz2`
(boot = FAT at sector 8192, rootfs = ext4 at sector 278528):

- **UART is OFF.** `/boot/config.txt` has `enable_uart`, `dtparam=uart0`, etc.
  all commented out; `cmdline.txt` has no `console=` (the DTB supplies
  `stdout-path = serial0:115200n8`). This is why HDMI was the only console.
- `serial-getty@ttyS0.service` **is** enabled in `getty.target.wants`.
- On the Zero 2 W, `enable_uart=1` swaps the header PL011 (`ttyAMA0`) with
  Bluetooth's mini-UART (`ttyS0`), so we enable getty on **both** ttys.
- Already present in the image: `phosphor-pid-control.service` (enabled),
  `phosphor-fan-control`, `phosphor-fan-monitor`, `phosphor-fan-presence-tach`,
  `start_hwmon.sh` + udev hwmon hook, `dropbear` SSH, `/bin/sh` root shell.
- Stock root password hash matches the published `0penBmc` default; the
  running unit's password is set locally and is **not** stored in this
  repository.
- No PWM/fan DT overlays are installed, and `dtparam=i2c_arm=on` is not set —
  both will be needed for the sensor + fan work after the console is up.

## 2. Wire the FTDI adapter (Pi powered separately)

| FTDI USB-TTL | Raspberry Pi Zero 2 W |
|---|---|
| GND | pin 6 (GND) |
| TX | GPIO15 / pin 10 (Pi RX) |
| RX | GPIO14 / pin 8 (Pi TX) |
| 3V3 | **not connected** |

Settings: **115200 baud, 8N1, no flow control**.

## 3. Enable UART on the Pi (one time, via HDMI)

```sh
cd /home/harsh/projects/zoho/serial
sudo sh enable_uart_on_pi.sh --reboot
```

The script backs up `config.txt`/`cmdline.txt`, adds
`enable_uart=1`, `dtparam=uart0=on`, `dtparam=i2c_arm=on`,
`console=serial0,115200`, and enables getty on `ttyS0` + `ttyAMA0`.

If the SD card is instead mounted on this host:

```sh
sudo sh enable_uart_on_pi.sh --bootdir /media/boot --rootdir /media/rootfs
```

## 4. Plug the FTDI into this host

No adapter is visible yet (`/dev/ttyUSB*` is absent). After plugging in:

```sh
ls -l /dev/serial/by-id/            # stable name, e.g. *FTDI*
dmesg | tail -30                    # confirm ftdi_sio attached
python3 serial/serial_console.py --list
```

Your user is in `dialout`, so no sudo should be needed for the port.

## 5. Agent-driven console usage

Run from `/home/harsh/projects/zoho`:

```sh
# Watch boot messages / verify the console (Ctrl-C to stop)
python3 serial/serial_console.py monitor --seconds 20 --log serial/boot.log

# Log in (password from --password or $BMC_PASSWORD; there is no default)
BMC_PASSWORD='...' python3 serial/serial_console.py login

# One command (JSON output is convenient for scripts)
python3 serial/serial_console.py cmd 'uptime' --json
python3 serial/serial_console.py cmd 'cat /sys/class/hwmon/hwmon*/temp*_input'

# Many commands, one per line, from a file
python3 serial/serial_console.py script thermal_probe.txt --json results.json

# Interactive terminal for manual work
python3 serial/serial_console.py shell
```

Useful first probes once logged in:

```sh
ls -l /dev/serial0 /dev/ttyAMA0 /dev/ttyS0
systemctl status serial-getty@ttyAMA0.service serial-getty@ttyS0.service
systemctl status phosphor-pid-control
find /etc /usr/share -iname '*pid*' -o -iname '*fan*' -o -iname '*hwmon*'
for f in /sys/class/hwmon/hwmon*; do echo "== $f"; ls "$f"; done
```

## 5.1 Change the root password

Keep credentials out of the repository and out of command history:

```sh
BMC_PASSWORD='current' python3 serial/set_root_password.py 'NewStrongPassword'
```

The script generates a crypt(3) hash on this host, writes it to
`/etc/shadow`, verifies it, then re-logs in with the new password. The new
password is never printed or saved. Use `--keep-session` to skip the re-login
test.

After the change, export the new password for later commands instead of
passing it on the command line:

```sh
export BMC_PASSWORD='NewStrongPassword'
```

## 6. Remaining project work (after console is up)

1. Attach the **TMP75** and bind `lm75` at `0x48` (see `PROJECT.md` §7).
2. PWM on GPIO18 is already enabled from the base DTB; no `dtoverlay=pwm`
   line is needed. Drive it through the 2N7000 inverter.
3. Identify the fan's PWM/TACH wires, then verify the 1N4148 tach interface
   stays within 0–3.3 V.
4. Configure `phosphor-pid-control` (zones, sensors, fans, PID gains) — this
   is the "swappable generic control algorithm" and is config-driven, which
   gives the required scalability to more sensor/fan pairs.
5. Verify tach RPM actually tracks commanded PWM changes, then run the real
   closed loop with the TMP75.

## Troubleshooting

- **No `/dev/ttyUSB0`:** `sudo modprobe ftdi_sio`; re-plug; check `dmesg`.
- **Garbage on console:** wrong baud (must be 115200) or TX/RX swapped.
- **No login prompt:** UART not enabled (repeat step 3), or getty unit
  missing for the active tty (check both `ttyS0` and `ttyAMA0`).
- **Login fails:** pass `--password` or set `$BMC_PASSWORD`. There is no
  built-in default; the repository does not contain a password.
- **SSH fallback:** dropbear is in the image; if the Pi gets an IP, plain
  `ssh root@<pi-ip>` also gives an agent-drivable shell.
