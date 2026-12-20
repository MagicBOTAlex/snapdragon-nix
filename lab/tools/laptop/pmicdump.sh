#!/usr/bin/env bash
# PMIC register blocks of the eDP backlight path: pmicdump.sh [TAG]  (sudo)
#   SID 3 GPIO4  (0x8b00)  backlight enable        (pmc8380, edp-bl-en-state)
#   SID 3 GPIO10 (0x9100)  regulator-edp-bl enable (pmc8380)
#   SID 0 GPIO5  (0xbc00)  LPG output pin, func3   (pmk8550 gpios at 0xb800)
#   SID 0 LPG ch0 (0xe800) / ch1 (0xe900)          (pmk8550 pwm) Reads through regmap debugfs; each line of
# the "registers" file is "rrrr: vv\n" (9 bytes), so dd can seek to a block.
# With TAG the output also goes to /var/tmp/pmic-TAG.
blk() {  # blk SID BASE LABEL
  local f=/sys/kernel/debug/regmap/0-0$1/registers
  printf '%-18s' "$3"
  dd if="$f" bs=9 skip=$(( $2 )) count=256 2>/dev/null | awk '{printf "%s", $2} NR%16==0{printf " "}'
  echo
}
{
  blk 0 0x1300 "sid0 pon (pwrkey)"
  blk 3 0x8b00 "sid3 gpio4 bl-en"
  blk 3 0x9100 "sid3 gpio10 bl-reg"
  blk 0 0xbc00 "sid0 gpio5 bl-pwm"
  blk 0 0xe800 "sid0 lpg ch0"
  blk 0 0xe900 "sid0 lpg ch1"
  sed -n '/backlight/,+3p' /sys/kernel/debug/pwm
} | tee ${1:+/var/tmp/pmic-$1}
