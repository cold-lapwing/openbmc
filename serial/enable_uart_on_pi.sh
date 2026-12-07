#!/bin/sh
# Enable the Raspberry Pi UART console on the OpenBMC image.
#
# Run this ON THE PI over HDMI (one time), or on a host with the SD card's
# boot/rootfs partitions mounted, passing --bootdir / --rootdir.
#
#   sudo sh enable_uart_on_pi.sh            # patch, then reboot manually
#   sudo sh enable_uart_on_pi.sh --reboot   # patch and reboot
#   sudo sh enable_uart_on_pi.sh --bootdir /media/boot --rootdir /media/rootfs
#
# Why this is needed: the shipped image has every uart line commented out in
# /boot/config.txt, so the header UART is dead. Also, on the Zero 2 W,
# enable_uart=1 swaps PL011 (ttyAMA0) onto GPIO 14/15 and pushes the mini
# UART (ttyS0) to Bluetooth. The image only enables serial-getty@ttyS0, so we
# enable getty on BOTH ttys and use the firmware alias "serial0" in cmdline.

set -eu

BOOTDIR=""
ROOTDIR=""
REBOOT=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --bootdir) BOOTDIR="$2"; shift 2 ;;
        --rootdir) ROOTDIR="$2"; shift 2 ;;
        --reboot) REBOOT=1; shift ;;
        *) echo "unknown option: $1" >&2; exit 1 ;;
    esac
done

if [ -z "$BOOTDIR" ]; then
    BOOTDIR=/boot
    [ -d /boot/firmware ] && BOOTDIR=/boot/firmware
fi
if [ -z "$ROOTDIR" ]; then
    ROOTDIR=/
fi

if [ ! -f "$BOOTDIR/config.txt" ]; then
    echo "no config.txt under $BOOTDIR" >&2
    exit 1
fi

# On a live system /boot may be read-only; on a mounted SD card it is already rw.
mount -o remount,rw "$BOOTDIR" 2>/dev/null || true

backup() {
    [ -e "$1" ] || return 0
    [ -e "$1.bak-uart" ] || cp -a "$1" "$1.bak-uart"
}

add_config() {
    key="$1"
    if grep -q "^[[:space:]]*${key}[[:space:]]*=" "$BOOTDIR/config.txt"; then
        echo "config.txt: '$key' already set"
    else
        printf '\n%s\n' "$key" >> "$BOOTDIR/config.txt"
        echo "config.txt: added '$key'"
    fi
}

backup "$BOOTDIR/config.txt"
backup "$BOOTDIR/cmdline.txt"

add_config "enable_uart=1"
add_config "dtparam=uart0=on"
add_config "dtparam=i2c_arm=on"

# Be explicit in the kernel command line; the DTB already has stdout-path=serial0.
if [ -f "$BOOTDIR/cmdline.txt" ]; then
    if grep -q 'console=serial0' "$BOOTDIR/cmdline.txt"; then
        echo "cmdline.txt: console already set"
    else
        printf '%s console=serial0,115200\n' "$(cat "$BOOTDIR/cmdline.txt")" \
            > "$BOOTDIR/cmdline.txt.new"
        mv "$BOOTDIR/cmdline.txt.new" "$BOOTDIR/cmdline.txt"
        echo "cmdline.txt: added console=serial0,115200"
    fi
fi

# Make sure a login shell exists on whichever UART ends up on the header.
GETTY_DIR="$ROOTDIR/etc/systemd/system/getty.target.wants"
if [ -d "$GETTY_DIR" ]; then
    for tty in ttyS0 ttyAMA0; do
        unit="$GETTY_DIR/serial-getty@${tty}.service"
        if [ -e "$unit" ]; then
            echo "getty: serial-getty@${tty}.service already enabled"
        else
            ln -sf /usr/lib/systemd/system/serial-getty@.service "$unit"
            echo "getty: enabled serial-getty@${tty}.service"
        fi
    done
fi

sync
echo
echo "UART enabled. Wiring: FTDI TX->Pi RX (GPIO15/pin10), RX->Pi TX (GPIO14/pin8), GND->GND."
echo "Baud 115200 8N1. Log in as root with the device password."
echo "After boot, verify on the Pi:  ls -l /dev/serial0 ; systemctl status serial-getty@ttyAMA0.service"
if [ "$REBOOT" -eq 1 ]; then
    echo "Rebooting now..."
    reboot
fi
