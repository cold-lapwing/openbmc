#!/bin/sh
# Host-side tests for fan_control.sh -- no hardware, no Pi.
#
# Builds a throwaway PWM "chip" and temperature file, runs one controller pass
# with FAN_ONCE=1, and checks the duty_cycle written. Covers inversion,
# proportional/stepwise/PID, the REAL_MODE failsafe and MIN_PWM.
#
# Usage: ./test_fan_control.sh
set -u

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CTRL="$HERE/fan_control.sh"
PERIOD=40000
pass=0
fail=0

# duty for fan% with invert flag and 40000 ns period
duty_for() {
    pwm=$1; invert=$2
    [ "$invert" = "1" ] && pwm=$((100 - pwm))
    echo $((pwm * PERIOD / 100))
}

run_case() {
    # fields: label algorithm temp setpoint kp invert real_mode min_pwm expect_fan_pct
    label=$1; alg=$2; temp=$3; setpoint=$4; kp=$5; invert=$6; real=$7; minpwm=$8; fanpct=$9
    T=$(mktemp -d)
    mkdir -p "$T/pwmchip0/pwm0"
    : > "$T/pwmchip0/export"
    echo 0 > "$T/pwmchip0/pwm0/period"
    echo 0 > "$T/pwmchip0/pwm0/duty_cycle"
    echo 0 > "$T/pwmchip0/pwm0/enable"
    [ "$temp" != "MISSING" ] && echo "$temp" > "$T/temp"
    printf 'pair_test:%s/temp:%s/pwmchip0:0:27:%s:%s:%s:%s\n' \
        "$T" "$T" "$setpoint" "$kp" "$PERIOD" "$invert" > "$T/pairs.conf"
    rm -f /tmp/fan_pid_pair_test /tmp/fan_stall_pair_test

    ALGORITHM="$alg" REAL_MODE="$real" TACH_ENABLE=0 STALL_DETECT=0 FAN_ONCE=1 \
        FAN_CONFIG="$T/pairs.conf" MIN_PWM="$minpwm" \
        sh "$CTRL" > "$T/out" 2>&1

    got=$(cat "$T/pwmchip0/pwm0/duty_cycle" 2>/dev/null)
    want=$(duty_for "$fanpct" "$invert")
    # The printed PWM must be the commanded value, not the post-inversion duty.
    if grep -Eq "PWM=$fanpct%" "$T/out"; then printed=ok; else printed=bad; fi
    if [ "$got" = "$want" ] && [ "$printed" = "ok" ]; then
        pass=$((pass + 1)); printf 'PASS  %-28s pwm=%s%% duty=%s\n' "$label" "$fanpct" "$got"
    else
        fail=$((fail + 1)); printf 'FAIL  %-28s want duty=%s got=%s print=%s (pwm=%s%%)\n' \
            "$label" "$want" "$got" "$printed" "$fanpct"
        sed 's/^/      /' "$T/out"
    fi
    rm -rf "$T"
}

# label                        alg           temp    setpt  kp   inv real min fan%
run_case "proportional 60C/45C" proportional  60000   45000  200  1  1    0   30
run_case "proportional below"    proportional  40000   45000  200  1  1    0   0
run_case "proportional no-inv"   proportional  60000   45000  200  0  1    0   30
run_case "stepwise 55C"          stepwise      55000   45000  200  1  1    0   80
run_case "pid 50C first pass"    pid           50000   45000  200  1  1    0   10
run_case "failsafe missing temp" proportional  MISSING 45000  200  1  1    0   100
run_case "min_pwm floors 40C"    proportional  40000   45000  200  1  1    40  40

# Stall detection needs tach: with TACH_ENABLE=0 and STALL_DETECT=1, three
# passes above the setpoint must stay at 45% and never print STALL.
T=$(mktemp -d)
mkdir -p "$T/pwmchip0/pwm0"
: > "$T/pwmchip0/export"
echo 0 > "$T/pwmchip0/pwm0/period"
echo 0 > "$T/pwmchip0/pwm0/duty_cycle"
echo 0 > "$T/pwmchip0/pwm0/enable"
echo 28000 > "$T/temp"
printf 'pair_test:%s/temp:%s/pwmchip0:0:27:26500:3000:%s:1\n' \
    "$T" "$T" "$PERIOD" > "$T/pairs.conf"
rm -f /tmp/fan_pid_pair_test /tmp/fan_stall_pair_test
stall=0
i=0
while [ "$i" -lt 3 ]; do
    out=$(REAL_MODE=1 TACH_ENABLE=0 STALL_DETECT=1 FAN_ONCE=1 \
        FAN_CONFIG="$T/pairs.conf" sh "$CTRL" 2>&1)
    echo "$out" | grep -q STALL && stall=1
    i=$((i + 1))
done
got=$(cat "$T/pwmchip0/pwm0/duty_cycle" 2>/dev/null)
if [ "$stall" = "0" ] && [ "$got" = "22000" ]; then
    pass=$((pass + 1)); printf 'PASS  %-28s stall gated by tach\n' "no false stall"
else
    fail=$((fail + 1)); printf 'FAIL  %-28s stall=%s duty=%s\n' "no false stall" "$stall" "$got"
fi
rm -rf "$T"

# read_rpm path: a stubbed gpiomon must be called with the internal pull-up
# (-B pull-up) and falling-edge mode, and 60 falling edges/s must decode to
# 1800 RPM (2 pulses/rev -> edges/s x 30).
T=$(mktemp -d)
mkdir -p "$T/pwmchip0/pwm0" "$T/bin"
: > "$T/pwmchip0/export"
echo 0 > "$T/pwmchip0/pwm0/period"
echo 0 > "$T/pwmchip0/pwm0/duty_cycle"
echo 0 > "$T/pwmchip0/pwm0/enable"
echo 28000 > "$T/temp"
printf 'pair_test:%s/temp:%s/pwmchip0:0:27:26500:3000:%s:1\n' \
    "$T" "$T" "$PERIOD" > "$T/pairs.conf"
cat > "$T/bin/gpiomon" <<'EOS'
#!/bin/sh
case "$1" in
    --help) echo '  -B, --bias=B  set line bias'; exit 0 ;;
esac
printf '%s\n' "$@" > "$FAKE_ARGS"
i=0
while [ "$i" -lt 60 ]; do echo falling; i=$((i + 1)); done
exec sleep 5
EOS
chmod +x "$T/bin/gpiomon"
out=$(PATH="$T/bin:$PATH" FAKE_ARGS="$T/args" REAL_MODE=1 TACH_ENABLE=1 \
    STALL_DETECT=0 FAN_ONCE=1 FAN_CONFIG="$T/pairs.conf" sh "$CTRL" 2>&1)
args=$(tr '\n' ' ' < "$T/args")
if echo "$out" | grep -q 'TACH=1800' \
    && echo "$args" | grep -q -- '-B pull-up' \
    && echo "$args" | grep -q -- '-f '; then
    pass=$((pass + 1)); printf 'PASS  %-28s rpm=%s args=%s\n' "tach bias + rpm" 1800 "$args"
else
    fail=$((fail + 1)); printf 'FAIL  %-28s args=%s\n' "tach bias + rpm" "$args"
    printf '%s\n' "$out" | sed 's/^/      /'
fi
rm -rf "$T"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
