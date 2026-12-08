# Add the fan-control package to the OpenBMC Raspberry Pi image.
IMAGE_INSTALL:append = " fan-control"

# Make the modules available even before fan-hw-init runs (the image has no
# systemd-modules-load, so fan_hw_init.sh also modprobes them explicitly).
KERNEL_MODULE_AUTOLOAD:append = " i2c-dev lm75 pwm-bcm2835"
