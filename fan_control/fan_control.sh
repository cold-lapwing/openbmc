#!/bin/sh
# Closed-loop PWM fan control for OpenBMC on Raspberry Pi.
# Generic, pluggable control algorithm + multiple sensor/fan pairs via config.
#
# Config: /etc/fan-control/pairs.conf
#   name:temp_file:pwm_chip_dir:pwm_number:tach_gpio:setpoint_mC:kp_x100:period_ns:invert
#   - temp_file: temperature in millidegrees. Either a sysfs file path (e.g.
#     /run/fan/temp0) or a phosphor-hwmon D-Bus reference
#     "@<bus>|<object-path>" (see read_temp below)
#   - pwm_chip_dir/pwm_number: /sys/class/pwm/pwmchipN and exported channel N
#   - tach_gpio: BCM GPIO number wired to the fan tach wire (2 pulses/rev)
#   - setpoint_mC: target temperature in millidegrees
#   - kp_x100: proportional gain x 100 (e.g. 200 = 2 % PWM per degree C)
#   - period_ns: PWM period in ns (40000 = 25 kHz)
#   - invert: 1 when an open-drain/high-side stage inverts the PWM signal
#
# Environment:
#   ALGORITHM=proportional|stepwise|pid   (default proportional)
#   REAL_MODE=1                          disable the built-in fake ramp;
#                                        missing/invalid input -> 100% failsafe
#   MIN_PWM=<percent>                    minimum commanded speed (default 0)
#   FAN_CONFIG=<path>                    config file override
#   FAN_INTERVAL=<seconds>               loop interval (default 1)
#   TACH_ENABLE=0                        skip tach reads (bench, no tach wired)
#   STALL_DETECT=0                       disable the stall->100% override
#   FAN_ONCE=1                           run one pass over the config then exit

set -u

CONFIG=${FAN_CONFIG:-/etc/fan-control/pairs.conf}
INTERVAL=${FAN_INTERVAL:-1}
ALGORITHM=${ALGORITHM:-proportional}
REAL_MODE=${REAL_MODE:-0}
MIN_PWM=${MIN_PWM:-0}
TACH_ENABLE=${TACH_ENABLE:-1}
STALL_DETECT=${STALL_DETECT:-1}
FAN_ONCE=${FAN_ONCE:-0}

# ---------- pluggable algorithms ----------
clamp() {
    v=$1
    [ "$v" -lt 0 ] && v=0
    [ "$v" -gt 100 ] && v=100
    echo "$v"
}

compute_pwm_proportional() {
    temp=$1; setpoint=$2; kp=$3
    err=$((temp - setpoint))
    pwm=$(((err * kp) / 100000))
    clamp "$pwm"
}

compute_pwm_stepwise() {
    temp=$1; setpoint=$2; kp=$3
    if [ "$temp" -lt 40000 ]; then pwm=20
    elif [ "$temp" -lt 50000 ]; then pwm=50
    elif [ "$temp" -lt 60000 ]; then pwm=80
    else pwm=100
    fi
    echo "$pwm"
}

compute_pwm_pid() {
    # Proportional + integral; state is per pair. Integral is clamped to
    # limit anti-windup (phase 5 suggestion). A real stepwise hysteresis
    # would be added in the stepwise function.
    temp=$1; setpoint=$2; kp=$3; name=$4
    state=/tmp/fan_pid_$name
    integral=0
    [ -f "$state" ] && integral=$(cat "$state")
    err=$((temp - setpoint))
    integral=$((integral + err))
    [ "$integral" -gt 100000 ] && integral=100000
    [ "$integral" -lt -100000 ] && integral=-100000
    echo "$integral" > "$state"
    pwm=$((((err * kp) + (integral / 20)) / 100000))
    clamp "$pwm"
}

compute_pwm() {
    case "$ALGORITHM" in
        stepwise) compute_pwm_stepwise "$@" ;;
        pid)      compute_pwm_pid "$@" ;;
        *)        compute_pwm_proportional "$@" ;;
    esac
}

# ---------- hardware helpers ----------
# Read a temperature in millidegrees. The spec is either a sysfs file path or
# a phosphor-hwmon D-Bus reference "@<bus>|<object-path>", e.g.
#   @xyz.openbmc_project.Hwmon-1.Hwmon1|/xyz/openbmc_project/sensors/temperature/tmp75
read_temp() {
    spec=$1
    case "$spec" in
        @*)
            rest=${spec#@}
            bus=${rest%%|*}
            obj=${rest#*|}
            if [ -z "$bus" ] || [ -z "$obj" ] || [ "$bus" = "$obj" ]; then
                echo ""
                return 0
            fi
            busctl get-property "$bus" "$obj" \
                xyz.openbmc_project.Sensor.Value Value 2>/dev/null |
                awk '{printf "%d", $2 * 1000}'
            ;;
        *)
            cat "$spec" 2>/dev/null
            ;;
    esac
}

setup_pwm() {
    local chip=$1 num=$2 period=$3
    local base="$chip/pwm$num"
    [ -e "$base" ] || echo "$num" > "$chip/export"
    echo 0 > "$base/enable" 2>/dev/null
    echo "$period" > "$base/period" 2>/dev/null
}

write_pwm() {
    local chip=$1 num=$2 pwm=$3 period=$4 invert=$5 duty
    if [ "$pwm" -lt "$MIN_PWM" ]; then pwm=$MIN_PWM; fi
    if [ "$invert" = "1" ]; then
        # 2N7000 open-drain stage: GPIO high -> fan PWM low -> fan slower.
        pwm=$((100 - pwm))
    fi
    duty=$((pwm * period / 100))
    echo "$duty" > "$chip/pwm$num/duty_cycle" 2>/dev/null
    echo 1 > "$chip/pwm$num/enable" 2>/dev/null
}

# Count falling edges in one second. gpiomon is preferred; sysfs polling is
# a fallback and may miss fast pulses.
#
# The fan tach is open-collector, so the line needs a pull-up. The external
# 47 kOhm resistors read marginal against the SoC, so enable the internal
# pull-up too when the installed gpiomon supports it.
read_rpm() {
    bcm=$1
    [ "$TACH_ENABLE" = "1" ] || { echo 0; return 0; }
    if command -v gpiomon >/dev/null 2>&1; then
        tmp=/tmp/gpiomon_$$
        bias=
        gpiomon --help 2>&1 | grep -q -- '--bias' && bias='-B pull-up'
        gpiomon $bias -f -F '%e' gpiochip0 "$bcm" > "$tmp" 2>/dev/null &
        gp=$!
        sleep 1
        kill "$gp" 2>/dev/null
        wait "$gp" 2>/dev/null
        edges=$(wc -l < "$tmp")
        rm -f "$tmp"
    else
        base=$(cat /sys/class/gpio/gpiochip*/base 2>/dev/null | head -n 1)
        path="/sys/class/gpio/gpio$((base + bcm))/value"
        [ -f "$path" ] || return 0
        edges=0; prev=1
        end=$(( $(date +%s) + 1 ))
        while [ "$(date +%s)" -lt "$end" ]; do
            v=$(cat "$path" 2>/dev/null)
            [ "$v" = "0" ] && [ "$prev" = "1" ] && edges=$((edges + 1))
            prev=$v
        done
    fi
    echo $((edges * 30))   # 2 pulses/rev -> RPM = falling edges/sec * 30
}

echo "fan_control: config=$CONFIG algorithm=$ALGORITHM interval=${INTERVAL}s real=$REAL_MODE minpwm=${MIN_PWM}% tach=$TACH_ENABLE stall=$STALL_DETECT once=$FAN_ONCE"

while true; do
    while IFS=: read -r name tempfile chip num tach setpoint kp period invert; do
        case "$name" in ''|'#'*) continue ;; esac
        [ -n "$invert" ] || invert=0

        fail=0
        temp=$(read_temp "$tempfile")
        case "$temp" in
            ''|*[!0-9-]*) fail=1 ;;
        esac

        if [ "$fail" = "1" ] && [ "$REAL_MODE" = "1" ]; then
            # Failsafe: missing or invalid temperature -> full speed.
            pwm=100
            temp=NA
        elif [ "$fail" = "1" ]; then
            # Demo-only fake ramp (35C -> 75C -> 35C).
            f=/tmp/fan_fake_ramp_$name
            t=0
            [ -f "$f" ] && t=$(cat "$f")
            t=$((t + 1))
            [ "$t" -gt 40 ] && t=0
            temp=$((35000 + t * 1000))
            echo "$t" > "$f"
            pwm=$(compute_pwm "$temp" "$setpoint" "$kp" "$name")
        else
            pwm=$(compute_pwm "$temp" "$setpoint" "$kp" "$name")
        fi

        # MIN_PWM is the effective floor: apply before reporting and writing.
        [ "$pwm" -lt "$MIN_PWM" ] && pwm=$MIN_PWM

        setup_pwm "$chip" "$num" "$period"
        write_pwm "$chip" "$num" "$pwm" "$period" "$invert"
        rpm=$(read_rpm "$tach")

        # Stall detection: several zero readings while commanded on. It needs a
        # tach signal to mean anything; with TACH_ENABLE=0 (fan not wired) a
        # zero RPM reading must not be mistaken for a stall.
        stall=0
        if [ "$STALL_DETECT" = "1" ] && [ "$TACH_ENABLE" = "1" ]; then
            state=/tmp/fan_stall_$name
            zero=0
            [ -f "$state" ] && zero=$(cat "$state")
            if [ "$pwm" -gt 0 ] && [ "$rpm" -eq 0 ]; then
                zero=$((zero + 1))
            else
                zero=0
            fi
            echo "$zero" > "$state"
            if [ "$zero" -ge 3 ]; then
                stall=1
                write_pwm "$chip" "$num" 100 "$period" "$invert"
            fi
        fi

        printf '%s  TEMP=%s mC  PWM=%s%%  TACH=%s RPM%s\n' \
            "$name" "$temp" "$pwm" "$rpm" "$([ "$stall" = "1" ] && echo '  STALL')"
    done < "$CONFIG"
    [ "$FAN_ONCE" = "1" ] && exit 0
    sleep "$INTERVAL"
done
