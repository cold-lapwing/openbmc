#!/bin/sh
# Capture fan-subsystem evidence from the Pi over the serial console.
#
# Usage:
#   BMC_PASSWORD='...' ./evidence/capture.sh [out.json]
#
# The Pi has no network/ssh in this setup, so the serial console is the
# transport. Set PORT to override /dev/ttyUSB0.
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PORT=${PORT:-/dev/ttyUSB0}
OUT=${1:-"$HERE/evidence-$(date +%Y%m%d-%H%M%S).json"}

if [ -z "${BMC_PASSWORD:-}" ]; then
    echo "BMC_PASSWORD is not set; export the Pi root password first." >&2
    exit 1
fi

exec python3 "$HERE/../serial/serial_console.py" \
    --port "$PORT" --timeout 30 \
    script "$HERE/commands.txt" --json "$OUT"
