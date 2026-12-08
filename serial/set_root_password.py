#!/usr/bin/env python3
"""
Change the OpenBMC root password over the serial console.

No password is stored in this repository. Supply the current password with
--password or BMC_PASSWORD, and the new password as an argument or through
BMC_NEW_PASSWORD.

Examples:
    BMC_PASSWORD='current' python3 serial/set_root_password.py 'NewStrongPassword'
    BMC_PASSWORD='current' BMC_NEW_PASSWORD='NewStrongPassword' \
        python3 serial/set_root_password.py

What it does:
  1. logs in and reads the current root entry in /etc/shadow,
  2. generates a crypt(3) hash in the same format on this host,
  3. replaces the hash with sed on the Pi,
  4. verifies the written hash and, unless --keep-session is given,
     re-logs in with the new password.

The new password is never printed or written to disk on this host.
"""

import argparse
import os
import re
import sys
import time
import warnings

warnings.filterwarnings("ignore", category=DeprecationWarning)
import crypt  # noqa: E402  (deprecated but present on Python < 3.13)

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_console import Console, find_port, LOGIN_RE  # noqa: E402

ROOT_RE = re.compile(r"^root:([^:]*):", re.MULTILINE)


def pick_method(old_hash):
    if old_hash.startswith("$6$"):
        return crypt.METHOD_SHA512
    if old_hash.startswith("$5$"):
        return crypt.METHOD_SHA256
    if old_hash.startswith("$1$"):
        return crypt.METHOD_MD5
    # Unknown/yescrypt/locked entry: glibc on the image handles $6$ fine.
    return crypt.METHOD_SHA512


def read_root_hash(console):
    out = console.run("grep ^root: /etc/shadow")
    m = ROOT_RE.search(out)
    if not m:
        raise RuntimeError("could not read the root entry from /etc/shadow")
    return m.group(1)


def main():
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument("new_password", nargs="?", default=os.environ.get("BMC_NEW_PASSWORD"))
    ap.add_argument("--password", default=os.environ.get("BMC_PASSWORD"),
                    help="current root password (or BMC_PASSWORD)")
    ap.add_argument("--user", default="root")
    ap.add_argument("--port", help="serial device (default: auto-detect FTDI)")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--timeout", type=float, default=30)
    ap.add_argument("--keep-session", action="store_true",
                    help="do not test a fresh login after the change")
    args = ap.parse_args()

    if not args.password:
        print("No current password: use --password or set BMC_PASSWORD.", file=sys.stderr)
        return 2
    if not args.new_password:
        print("No new password: pass it as an argument or set BMC_NEW_PASSWORD.", file=sys.stderr)
        return 2
    if args.new_password == args.password:
        print("New password matches the current one; refusing.", file=sys.stderr)
        return 2

    port = find_port(args.port)
    if not port:
        print("No FTDI serial port found. Plug in the adapter and re-run --list.", file=sys.stderr)
        return 2

    console = Console(port, args.baud)
    try:
        console.login(args.user, args.password, args.timeout)

        old_hash = read_root_hash(console)
        method = pick_method(old_hash)
        new_hash = crypt.crypt(args.new_password, crypt.mksalt(method))
        if not new_hash:
            print("crypt() failed on this host.", file=sys.stderr)
            return 3
        # SHA-512/MD5 crypt alphabets never contain '#', so it is a safe sed delimiter.
        if "#" in new_hash:
            print("Unexpected '#' in generated hash; aborting.", file=sys.stderr)
            return 3

        cmd = "sed -i 's#^root:[^:]*:#root:%s:#' /etc/shadow" % new_hash
        console.run(cmd)

        written = read_root_hash(console)
        if written != new_hash:
            print("Verification failed: /etc/shadow was not updated.", file=sys.stderr)
            return 3
        print("PASS: /etc/shadow root hash updated.")

        if args.keep_session:
            print("Skipped login test (--keep-session).")
            return 0

        # Drop the current shell and wait for a real login prompt before
        # testing the new password, so a still-open shell cannot pass.
        console.drain(quiet=0.2, timeout=2)
        console.buf.clear()
        console.send("exit")
        try:
            console.read_until(lambda b: LOGIN_RE.search(b), 10)
        except TimeoutError:
            print("No login prompt after 'exit'; retrying once.", file=sys.stderr)
            console.send("exit")
            time.sleep(1.0)
        for attempt in range(1, 4):
            try:
                console.login(args.user, args.new_password, args.timeout)
                print("PASS: logged back in with the new password.")
                return 0
            except Exception as exc:  # noqa: BLE001
                print("Login attempt %d failed: %s" % (attempt, exc), file=sys.stderr)
                time.sleep(1.0)
        print(
            "WARNING: the hash was written, but automatic re-login failed. "
            "Try a manual login before rebooting.",
            file=sys.stderr,
        )
        return 4
    finally:
        console.close()


if __name__ == "__main__":
    sys.exit(main())
