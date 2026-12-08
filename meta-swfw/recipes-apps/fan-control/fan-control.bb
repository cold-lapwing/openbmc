SUMMARY = "Closed-loop PWM fan control for the OpenBMC Raspberry Pi Zero 2 W"
DESCRIPTION = "Installs the fan bring-up/control scripts, systemd units, pair \
configuration and the phosphor-hwmon device config for the TMP75 sensor."
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/MIT;md5=0835ade698e0bcf8506ecda2f7b4f302"

# Keep a single source of truth: pull the scripts/units straight from the
# repository's fan_control/ directory instead of copying them into files/.
FILESEXTRAPATHS:prepend := "${THISDIR}/../../../fan_control:${THISDIR}/../../../fan_control/systemd:"

SRC_URI = " \
    file://fan_control.sh \
    file://fan_hw_init.sh \
    file://fan-hw-init.service \
    file://fan-control.service \
    file://fan-control.env \
    file://pairs.conf \
    file://phosphor-hwmon.conf \
"
S = "${WORKDIR}"

inherit systemd

SYSTEMD_SERVICE:${PN} = "fan-hw-init.service fan-control.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

# Runtime tools used by the scripts and the kernel modules they load.
RDEPENDS:${PN} += " \
    kernel-module-i2c-dev \
    kernel-module-lm75 \
    kernel-module-pwm-bcm2835 \
"
RRECOMMENDS:${PN} += "phosphor-hwmon i2c-tools libgpiod-tools"

HWMON_CONF_DIR = "${sysconfdir}/default/obmc/hwmon/devices/platform/soc/3f804000.i2c/i2c-1"

do_install() {
    install -d ${D}${bindir}
    install -m 0755 ${WORKDIR}/fan_control.sh ${D}${bindir}/fan_control.sh
    install -m 0755 ${WORKDIR}/fan_hw_init.sh ${D}${bindir}/fan_hw_init.sh

    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${WORKDIR}/fan-hw-init.service ${D}${systemd_system_unitdir}/
    install -m 0644 ${WORKDIR}/fan-control.service ${D}${systemd_system_unitdir}/

    install -d ${D}${sysconfdir}/fan-control
    install -m 0644 ${WORKDIR}/fan-control.env ${D}${sysconfdir}/fan-control/
    install -m 0644 ${WORKDIR}/pairs.conf ${D}${sysconfdir}/fan-control/

    # phosphor-hwmon starts automatically (udev) as soon as lm75 binds 0x48.
    install -d ${D}${HWMON_CONF_DIR}
    install -m 0644 ${WORKDIR}/phosphor-hwmon.conf ${D}${HWMON_CONF_DIR}/1-0048.conf
}

FILES:${PN} += " \
    ${systemd_system_unitdir}/fan-hw-init.service \
    ${systemd_system_unitdir}/fan-control.service \
    ${sysconfdir}/fan-control/fan-control.env \
    ${sysconfdir}/fan-control/pairs.conf \
    ${sysconfdir}/default/obmc/hwmon/devices/platform/soc/3f804000.i2c/i2c-1/1-0048.conf \
"
