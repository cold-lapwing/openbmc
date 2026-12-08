#!/usr/bin/env python3
"""Drive the Arduino Nano fan bench sketch and record a PWM -> RPM table.

The sketch (../fan_test.ino) accepts a line "0".."100" on the serial port and
prints "PWM=<pct>%  RPM=<rpm>" once per second. This script opens the port
once (so the DTR auto-reset happens exactly once), sweeps a list of duty
cycles, and prints the min/max RPM observed at each one.

Usage:
    ./sweep.py                     # default port via /dev/serial/by-id
    ./sweep.py /dev/ttyUSB1        # explicit port
    PORT=/dev/ttyUSB1 ./sweep.py   # same, via env
"""

import os
import re
import sys
import time
import glob

import serial


def find_port() -> str:
    if len(sys.argv) > 1:
        return sys.argv[1]
    if os.environ.get("PORT"):
        return os.environ["PORT"]
    by_id = glob.glob("/dev/serial/by-id/*FTDI*") or glob.glob("/dev/serial/by-id/*")
    if by_id:
        return by_id[0]
    ports = glob.glob("/dev/ttyUSB*")
    if not ports:
        raise SystemExit("no serial port found")
    return sorted(ports)[0]


def main() -> int:
    port = find_port()
    print(f"port: {port}")
    s = serial.Serial(port, 115200, timeout=0.3)
    time.sleep(2.2)  # let the board boot after the DTR reset on open
    s.reset_input_buffer()

    def collect(seconds: float):
        deadline = time.time() + seconds
        buf = b""
        while time.time() < deadline:
            buf += s.read(512)
        return re.findall(r"PWM=(\d+)%\s+RPM=(\d+)", buf.decode(errors="replace"))

    collect(0.6)  # drain the banner

    print(f"{'set':>4} {'PWM':>4} {'RPM(min-max)':>14}")
    try:
        for pct in (100, 80, 60, 50, 40, 30, 20, 10, 5, 0):
            s.reset_input_buffer()
            s.write(f"{pct}\n".encode())
            time.sleep(0.5)
            pairs = collect(1.8)
            if not pairs:
                print(f"{pct:>4}  ---  (no output)")
                continue
            rpms = [int(r) for _, r in pairs]
            print(f"{pct:>4} {pairs[-1][0]:>4}   {min(rpms):>5}-{max(rpms):<5} n={len(pairs)}")
    finally:
        s.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
