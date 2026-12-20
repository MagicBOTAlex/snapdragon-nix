#!/usr/bin/env bash
# What is still wrong after a hibernation restore?  sudo hibreport.sh
# - eDP pixel/link RCG registers (healthy: pixel CFG 0x2301 M 0x0d1b N 0x9e59 D 0x913e,
#   link CFG 0x401) and the real interface refresh rate
# - kernel messages since the restore that look like trouble
# - sound cards
f=/sys/kernel/debug/regmap/af00000.clock-controller/registers; w=$(head -1 $f | wc -c)
rd() { dd if=$f bs=$w skip=$(( $1 / 4 )) count=1 2>/dev/null | awk '{print $2}'; }
echo "pixel rcg: CFG=$(rd 0x82a4) M=$(rd 0x82a8) N=$(rd 0x82ac) D=$(rd 0x82b0)   link rcg: CFG=$(rd 0x82bc)"
grep -q iomem=relaxed /proc/cmdline && { python3 ~botsnap/intffps.py 1; ~botsnap/gfxtest.sh underrun; }
echo "--- kernel messages since the restore"
dmesg | awk '/PM: hibernation: hibernation exit/{f=1; buf=""} f{buf=buf $0 "\n"} END{printf "%s", buf}' |
  grep -i -E "fail|error|timeout|timed out|unable to|cannot|warning|oops|nack|stuck|not disconnected|restore:|reprogram|resync" |
  grep -v -E "PM: calling|returned 0|audit|Modules linked|Tainted|pstate|^\[ *[0-9.]+\] +x[0-9]+ ?:|hibernate-p" |
  cut -c1-170 | sed 's/^\[ *[0-9.]*\] //' | sort | uniq -c | sort -rn | head -40
echo "--- sound cards"; cat /proc/asound/cards
