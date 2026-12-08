#!/usr/bin/env python3
"""
Agent-friendly serial console driver for the OpenBMC Raspberry Pi (Zero 2 W).

The FTDI USB<->TTL adapter is expected on the Pi GPIO header UART:
    FTDI GND  -> Pi GND  (pin 6)
    FTDI TX   -> Pi RX   (GPIO15 / pin 10)
    FTDI RX   -> Pi TX   (GPIO14 / pin 8)
    FTDI 3V3  -> NOT connected (power the Pi separately)

The Pi must first be prepared with enable_uart_on_pi.sh (run once over HDMI).

Examples:
    python3 serial_console.py --list
    python3 serial_console.py monitor --seconds 20
    BMC_PASSWORD='...' python3 serial_console.py login
    BMC_PASSWORD='...' python3 serial_console.py cmd 'uptime'
    python3 serial_console.py cmd 'cat /sys/class/hwmon/hwmon0/temp1_input' --json
    python3 serial_console.py script commands.txt --json results.json
    BMC_PASSWORD='...' python3 serial_console.py shell

The password is never hard-coded. Pass it with --password or set the
BMC_PASSWORD environment variable.
"""

import argparse
import json
import os
import re
import sys
import threading
import time

import serial
from serial.tools import list_ports

FTDI_VIDS = {0x0403}
LOGIN_RE = re.compile(rb"(?im)(?:login|username)\s*:")
PASS_RE = re.compile(rb"(?im)password\s*:")
PROMPT_RE = re.compile(rb"(?m)^[^\r\n]{0,100}(?:#|\$)\s*$")
ANSI_RE = re.compile(rb"\x1b\[[0-9;?]*[ -/]*[@-~]")


def find_port(explicit=None):
    """Return an explicit port or auto-detect an FTDI USB-serial adapter."""
    if explicit:
        return explicit
    matches = []
    for p in list_ports.comports():
        vid = getattr(p, "vid", None)
        desc = (p.description or "").lower()
        if vid in FTDI_VIDS or "ftdi" in desc or "usb serial" in desc:
            matches.append(p)
    if not matches:
        return None
    # Prefer /dev/serial/by-id paths where available (stable across reboots).
    for p in matches:
        if "/dev/serial/by-id" in (p.device or ""):
            return p.device
    return matches[0].device


class Console:
    def __init__(self, port, baud=115200, logfile=None, trace=False):
        self.ser = serial.serial_for_url(
            port,
            baudrate=baud,
            bytesize=serial.EIGHTBITS,
            parity=serial.PARITY_NONE,
            stopbits=serial.STOPBITS_ONE,
            timeout=0.2,
            write_timeout=3,
            xonxoff=False,
            rtscts=False,
            dsrdtr=False,
        )
        self.buf = bytearray()
        self.logfile = logfile
        self.trace = trace
        self.seq = 0
        self._logf = open(logfile, "ab") if logfile else None

    # ---------- low level ----------
    def close(self):
        if self._logf:
            self._logf.close()
        self.ser.close()

    def _emit(self, data):
        if not data:
            return
        if self.trace:
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
        if self._logf:
            self._logf.write(("%s  " % time.strftime("%Y-%m-%dT%H:%M:%S")).encode())
            self._logf.write(data.replace(b"\r", b""))
            self._logf.flush()

    def _read_chunk(self):
        waiting = self.ser.in_waiting
        data = self.ser.read(max(1, waiting))
        if data:
            self.buf.extend(data)
            self._emit(data)
        return data

    def drain(self, quiet=0.35, timeout=5):
        """Read until the line has been quiet for `quiet` seconds."""
        end = time.time() + timeout
        last = time.time()
        while time.time() < end:
            if self._read_chunk():
                last = time.time()
            elif time.time() - last >= quiet:
                break
        return bytes(self.buf)

    def read_until(self, predicate, timeout=10):
        """Read until predicate(bytes) is truthy. Returns the whole buffer."""
        end = time.time() + timeout
        while time.time() < end:
            if predicate(bytes(self.buf)):
                return bytes(self.buf)
            self._read_chunk()
        raise TimeoutError("timed out waiting for expected serial output")

    def send(self, line):
        self.ser.write((line + "\n").encode())
        self.ser.flush()

    # ---------- session ----------
    def wait_ready(self, timeout=15):
        self.drain(quiet=0.2, timeout=2)
        self.send("")
        try:
            data = self.read_until(
                lambda b: LOGIN_RE.search(b) or PROMPT_RE.search(b), timeout
            )
        except TimeoutError:
            return "unknown"
        if LOGIN_RE.search(data):
            return "login"
        if PROMPT_RE.search(data):
            return "shell"
        return "unknown"

    def login(self, user="root", password=None, timeout=20):
        state = self.wait_ready(timeout)
        if state == "login":
            self.buf.clear()
            self.send(user)
            self.read_until(lambda b: PASS_RE.search(b), timeout)
            self.buf.clear()
            if password is not None:
                self.send(password)
            else:
                self.send("")
            # Wait for the shell prompt (or a repeated login prompt on failure)
            # before issuing any further commands.
            try:
                data = self.read_until(
                    lambda b: PROMPT_RE.search(b) or LOGIN_RE.search(b), timeout
                )
            except TimeoutError:
                data = bytes(self.buf)
            if LOGIN_RE.search(data):
                raise RuntimeError("login rejected - check username/password")
        elif state != "shell":
            self.send("")
            time.sleep(0.5)
        # Confirm we have a shell by issuing a sentinel command.
        self.drain(quiet=0.2, timeout=2)
        self.buf.clear()
        if self._confirm_shell(timeout):
            return True
        raise RuntimeError(
            "could not get a shell prompt; check wiring, baud rate, UART enable, "
            "and credentials"
        )

    def _confirm_shell(self, timeout=10):
        tag = "__READY_%d__" % os.getpid()
        self.send("echo %s" % tag)
        needle = tag.encode()
        try:
            self.read_until(lambda b: b.count(needle) >= 2, timeout)
        except TimeoutError:
            return False
        self.buf.clear()
        return True

    # ---------- commands ----------
    @staticmethod
    def _clean_output(raw, cmd, tag):
        text = ANSI_RE.sub(b"", raw).replace(b"\r", b"").decode("utf-8", "replace")
        tagpos = []
        start = 0
        while True:
            i = text.find(tag, start)
            if i < 0:
                break
            tagpos.append(i)
            start = i + len(tag)
        end = tagpos[-1] if tagpos else len(text)
        text = text[:end]
        prompt_prefix = re.compile(r"^(?:[^\s:#$]+@[^\s:]+:[^\s]*)[#$]\s*")
        lines = text.split("\n")
        # Drop prompt prefixes, echoed command lines and the echoed sentinel.
        cleaned = []
        for line in lines:
            s = line.strip()
            s = prompt_prefix.sub("", s).strip()
            if not s:
                continue
            if s == cmd.strip():
                continue
            if ("echo " + tag) in s or tag in s:
                continue
            cleaned.append(s)
        while cleaned and not cleaned[0].strip():
            cleaned.pop(0)
        while cleaned and not cleaned[-1].strip():
            cleaned.pop()
        return "\n".join(cleaned)

    def run(self, cmd, timeout=30):
        self.seq += 1
        tag = "__EOC_%d_%d__" % (os.getpid(), self.seq)
        # Flush trailing bytes from the previous command before starting.
        self.drain(quiet=0.3, timeout=2)
        self.buf.clear()
        self.send(cmd)
        # Give the tty time to echo the command before injecting the sentinel,
        # otherwise the two writes interleave and corrupt the captured output.
        time.sleep(0.4)
        self.send("echo " + tag)
        needle = tag.encode()
        raw = self.read_until(lambda b: b.count(needle) >= 2, timeout)
        return self._clean_output(raw, cmd, tag)

    def monitor(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            self._read_chunk()
            if not self.ser.in_waiting:
                time.sleep(0.05)
        return bytes(self.buf)

    def interactive(self):
        def from_serial():
            while True:
                data = self.ser.read(1)
                if data:
                    self._emit(data)
                    sys.stdout.buffer.write(data)
                    sys.stdout.buffer.flush()

        def to_serial():
            while True:
                data = sys.stdin.buffer.read(1)
                if not data:
                    break
                self.ser.write(data)
                self.ser.flush()

        t = threading.Thread(target=from_serial, daemon=True)
        t.start()
        try:
            to_serial()
        except KeyboardInterrupt:
            pass


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)

    def common(parser, suppress=False):
        def add(*names, **kwargs):
            if suppress:
                kwargs["default"] = argparse.SUPPRESS
            parser.add_argument(*names, **kwargs)

        add("--port", help="serial device (default: auto-detect FTDI)")
        add("--baud", type=int, default=115200)
        add("--log", help="append raw traffic to this file")
        add("--trace", action="store_true", help="echo raw serial traffic to stdout")
        add("--user", default="root")
        add("--password", default=os.environ.get("BMC_PASSWORD"))
        add("--timeout", type=float, default=30, help="per-command timeout")
        add("--json", nargs="?", const="-", help="JSON output (optional file)")

    common(ap)
    ap.add_argument("--list", action="store_true", help="list serial ports and exit")
    sub = ap.add_subparsers(dest="action")

    for name, help_text in (
        ("list", "list candidate serial ports"),
        ("login", "log in and verify a shell"),
        ("shell", "interactive terminal"),
    ):
        p = sub.add_parser(name, help=help_text)
        common(p, suppress=True)

    m = sub.add_parser("monitor", help="capture raw output (e.g. during boot)")
    common(m, suppress=True)
    m.add_argument("--seconds", type=float, default=20)

    c = sub.add_parser("cmd", help="run one shell command")
    common(c, suppress=True)
    c.add_argument("command")

    s = sub.add_parser("script", help="run one command per line from a file")
    common(s, suppress=True)
    s.add_argument("file")

    args = ap.parse_args()

    if args.list or args.action is None:
        args.action = "list"

    if args.action == "list":
        for p in list_ports.comports():
            print("%-24s vid=%s pid=%s  %s" % (
                p.device,
                hex(p.vid) if getattr(p, "vid", None) else "----",
                hex(p.pid) if getattr(p, "pid", None) else "----",
                p.description,
            ))
        return 0

    port = find_port(args.port)
    if not port:
        print("No FTDI serial port found. Plug in the adapter and re-run --list.", file=sys.stderr)
        return 2
    print("Using serial port: %s @ %d baud" % (port, args.baud), file=sys.stderr)

    console = Console(port, args.baud, args.log, args.trace)
    try:
        if args.action == "monitor":
            console.monitor(args.seconds)
            return 0

        if not args.password:
            print(
                "No password supplied: use --password or set BMC_PASSWORD.",
                file=sys.stderr,
            )
            return 2

        console.login(args.user, args.password)

        if args.action == "login":
            print("LOGGED_IN")
            return 0

        if args.action == "cmd":
            out = console.run(args.command, args.timeout)
            if args.json:
                payload = json.dumps({"command": args.command, "output": out}, indent=2)
                if args.json == "-":
                    print(payload)
                else:
                    with open(args.json, "w") as f:
                        f.write(payload + "\n")
            else:
                print(out)
            return 0

        if args.action == "script":
            with open(args.file) as f:
                commands = [
                    line.strip() for line in f
                    if line.strip() and not line.lstrip().startswith("#")
                ]
            results = []
            for command in commands:
                out = console.run(command, args.timeout)
                results.append({"command": command, "output": out})
                print("### %s\n%s" % (command, out))
            if args.json and args.json != "-":
                with open(args.json, "w") as f:
                    json.dump(results, f, indent=2)
            return 0

        if args.action == "shell":
            console.interactive()
            return 0
    finally:
        console.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
