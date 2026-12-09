#!/bin/sh
# One-shot fan-subsystem bring-up for the OpenBMC Raspberry Pi image.
#
# This image has no systemd-modules-load service, so /etc/modules-load.d is
# ignored and both modules and the exported PWM channel vanish on reboot. This
# script restores them idempotently, binds the TMP75 if it responds, and
# publishes a stable temperature path for the controller.
set -u

CHIP=/sys/class/pwm/pwmchip0
PERIOD=${FAN_PWM_PERIOD:-40000}   # 25 kHz
HWMON_ID=${FAN_HWMON_ID:-1}       # phosphor-hwmon instance id -> bus suffix
HWMON_LABEL=${FAN_HWMON_LABEL:-tmp75}
log() { echo "fan_hw_init: $*"; }

# --- kernel modules ---------------------------------------------------------
modprobe i2c-dev 2>/dev/null || log "i2c-dev load failed"
modprobe pwm-bcm2835 2>/dev/null || log "pwm-bcm2835 load failed"
modprobe lm75 2>/dev/null || true

# --- TMP75 (optional) -------------------------------------------------------
if [ -e /dev/i2c-1 ]; then
    # "48" when unbound, "UU" when a driver already owns the address.
    if i2cdetect -y 1 2>/dev/null | grep -Eq '(^| )(48|UU)( |$)'; then
        if [ ! -e /sys/bus/i2c/devices/1-0048 ]; then
            echo lm75 0x48 > /sys/bus/i2c/devices/i2c-1/new_device 2>/dev/null
        fi
        log "TMP75 present, bound at 0x48"
    else
        log "no device at 0x48 (TMP75 not fitted?)"
    fi
else
    log "/dev/i2c-1 missing"
fi

# --- phosphor-hwmon registration --------------------------------------------
# Publish the TMP75 on the standard OpenBMC sensor bus so tools (web UI,
# Redfish, pid-control) can consume it:
#   bus xyz.openbmc_project.Hwmon-<id>.Hwmon1
#   obj /xyz/openbmc_project/sensors/temperature/<label>
# The udev hook (start_hwmon.sh) needs a per-device env file; if the device is
# already bound, udev already ran, so we create the file and re-trigger it.
if [ -e /sys/bus/i2c/devices/1-0048 ]; then
    DEVLINK=$(cd /sys/bus/i2c/devices/1-0048 2>/dev/null && pwd -P)
    DEVPATH=${DEVLINK#/sys}           # /devices/... (form %I unescapes to)
    CONF=/etc/default/obmc/hwmon${DEVPATH}.conf
    mkdir -p "$(dirname "$CONF")"
    {
        echo "HW_SENSOR_ID=${HWMON_ID}"
        echo "INTERVAL=1000000"
        echo "LABEL_temp1=${HWMON_LABEL}"
    } > "$CONF"
    HWMONDEV=""
    for h in "$DEVLINK"/hwmon/hwmon*; do
        [ -e "$h" ] && { HWMONDEV=$(basename "$h"); break; }
    done
    if [ -n "$HWMONDEV" ] && [ -x /usr/bin/start_hwmon.sh ]; then
        /usr/bin/start_hwmon.sh start "${DEVPATH}/hwmon/${HWMONDEV}" "" \
            >/dev/null 2>&1 || true
        # Wait (bounded) until the sensor is readable so fan-control starts
        # with a live value instead of a one-cycle failsafe.
        if command -v busctl >/dev/null 2>&1; then
            i=0; v=""
            while [ "$i" -lt 10 ]; do
                v=$(busctl get-property \
                    "xyz.openbmc_project.Hwmon-${HWMON_ID}.Hwmon1" \
                    "/xyz/openbmc_project/sensors/temperature/${HWMON_LABEL}" \
                    xyz.openbmc_project.Sensor.Value Value 2>/dev/null)
                [ -n "$v" ] && break
                i=$((i + 1)); sleep 1
            done
            log "phosphor-hwmon value: ${v:-unavailable}"
        fi
        log "phosphor-hwmon: xyz.openbmc_project.Hwmon-${HWMON_ID}.Hwmon1" \
            "/temperature/${HWMON_LABEL}"
    else
        log "phosphor-hwmon: no hwmon node for 1-0048"
    fi
fi

# --- PWM channel ------------------------------------------------------------
if [ -e "$CHIP" ]; then
    [ -e "$CHIP/pwm0" ] || echo 0 > "$CHIP/export" 2>/dev/null
    echo "$PERIOD" > "$CHIP/pwm0/period" 2>/dev/null
    # duty 0 = full speed through the inverting 2N7000 stage: safe default.
    echo 0 > "$CHIP/pwm0/duty_cycle" 2>/dev/null
    echo 1 > "$CHIP/pwm0/enable" 2>/dev/null
    log "pwm0 period=$(cat "$CHIP/pwm0/period" 2>/dev/null) duty=$(cat "$CHIP/pwm0/duty_cycle" 2>/dev/null) enable=$(cat "$CHIP/pwm0/enable" 2>/dev/null)"
else
    log "pwmchip0 missing (pwm-bcm2835 not loaded?)"
fi

# --- stable temperature path ------------------------------------------------
mkdir -p /run/fan
TMP=""
for hw in /sys/class/hwmon/hwmon*; do
    n=$(cat "$hw/name" 2>/dev/null)
    if [ "$n" = "tmp75" ] || [ "$n" = "lm75" ]; then
        TMP="$hw/temp1_input"
        break
    fi
done
if [ -n "$TMP" ]; then
    ln -sfn "$TMP" /run/fan/temp0
    log "temp0 -> $TMP ($(cat "$TMP" 2>/dev/null) mC)"
else
    # Do NOT fall back to /sys/class/hwmon/hwmon0: that is the SoC thermal
    # zone (cpu_thermal), not the TMP75. Publishing it would hide a dead
    # sensor and feed the loop the wrong temperature.
    rm -f /run/fan/temp0
    log "no tmp75/lm75 temperature source found"
    exit 1
fi

exit 0
