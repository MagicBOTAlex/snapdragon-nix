#!/usr/bin/env bash
# SUPERSEDED: the IR LED is on a TI LM3644 (CCI0 0x63, pkgs/leds-lm3644), not on the
# PM8550 flash outputs; this tool is kept as the record of that test.
# IR LED bring-up test: PM8550 flash channels 1+4 with the hardware strobe on
# PM8550 GPIO1, as Windows fires the IR LED. Root. No reboot needed.
# Needs pmicpoke.ko (lab/tools/laptop/pmicpoke) for the registers Linux has no
# interface for (HW strobe bits, 0xee67, PM8550 GPIO1).
#
#   irled.sh dump                 flash 0xee40-0xee6f + GPIO1 0x8840-0x8846
#   irled.sh sw  [MA_PER_CH]      SW strobe ch1+ch4 together, 100 ms, during capture
#   irled.sh hw  [MA_PER_CH]      Windows sequence: HW strobe ch1+ch4, GPIO1 high 100 ms
#   irled.sh restore              GPIO1 back to input/low, strobe back to SW, channels off
#
# Each test runs irshot.sh (PICK=max) while the LED is pulsed repeatedly and
# prints the per-frame brightness sums; compare with a "none" run.
set -u
P=/sys/kernel/debug/pmicpoke
R=/sys/kernel/debug/regmap/0-01/registers
MA=${2:-50}                       # mA per channel, default 50 (Windows: 350)
IRSHOT=${IRSHOT:-$HOME/irshot.sh}

w() { echo "$1 $2" > $P || { echo "write $1 failed"; exit 1; }; }
rd() { dd if=$R bs=9 skip=$(( $1 )) count=${2:-1} 2>/dev/null | awk '{printf "%s ", $0}'; echo; }

[ -e $P ] || { echo "load pmicpoke.ko first (insmod)"; exit 1; }
# sensor at max exposure and gain, so a faint IR return still shows
SD=/dev/$(basename $(dirname $(grep -l '^hm1092' /sys/class/video4linux/v4l-subdev*/name)))
V4=$(ls -d /nix/store/*-v4l-utils-*/bin | head -1)
[ "${1:-}" != dump ] && [ "${1:-}" != restore ] && \
  $V4/v4l2-ctl -d $SD -c exposure=746,analogue_gain=240
(( MA >= 5 && MA <= 350 )) || { echo "MA_PER_CH must be 5..350"; exit 1; }

# ITARGET: 12.5 mA steps (IRESOLUTION bit 0 = 12.5 mA), code = mA/12.5 - 1
code=$(( MA * 10 / 125 - 1 )); (( code < 0 )) && code=0

arm() {  # $1 = strobe byte for ch1/ch4 (0x01 SW, 0x05 HW level active-high)
  w 0xee46 0x00                   # module off while configuring
  w 0xee4e 0x00                   # channels off
  w 0xee49 0x00                   # IRESOLUTION 12.5 mA on all channels
  w 0xee42 $code; w 0xee45 $code  # ITARGET ch1, ch4
  w 0xee3e 0x8a; w 0xee41 0x8a    # CHAN_TIMER ch1, ch4: enabled, 10 x 10 ms = 100 ms
  w 0xee4a $1;   w 0xee4d $1      # CHAN_STROBE ch1, ch4
}

case "${1:-}" in
  dump)
    echo "flash"; rd 0xee3e 4; rd 0xee40 16; rd 0xee60 16
    echo "gpio1"; rd 0x8840 7 ;;
  sw)
    arm 0x01
    w 0xee46 0x80                 # module enable
    ( for i in $(seq 1 30); do w 0xee4e 0x09; sleep 0.11; w 0xee4e 0x00; sleep 0.1; done ) &
    PICK=max $IRSHOT sw-$MA 40; wait
    $0 restore ;;
  hw)
    arm 0x05
    w 0xee67 0x00                 # as Windows does for HW strobe
    # GPIO1: digital output, VIN0, pull-down 10uA, CMOS low drive, source low
    w 0x8846 0x00; w 0x8840 0x01; w 0x8841 0x00; w 0x8842 0x04
    w 0x8845 0x01; w 0x8844 0x00; w 0x8846 0x80
    w 0xee46 0x80; w 0xee4e 0x09  # module + ch1/ch4 enabled, waiting for strobe
    ( for i in $(seq 1 30); do w 0x8844 0x80; sleep 0.1; w 0x8844 0x00; sleep 0.1; done ) &
    PICK=max $IRSHOT hw-$MA 40; wait
    $0 restore ;;
  none)
    PICK=max $IRSHOT none 40 ;;
  restore)
    w 0xee4e 0x00; w 0xee46 0x00
    w 0xee4a 0x01; w 0xee4b 0x01; w 0xee4c 0x01; w 0xee4d 0x01
    w 0xee67 0x01
    w 0x8844 0x00; w 0x8840 0x00
    echo restored; rd 0xee4a 4; rd 0x8840 7 ;;
  *) sed -n '2,13p' "$0"; exit 1 ;;
esac
