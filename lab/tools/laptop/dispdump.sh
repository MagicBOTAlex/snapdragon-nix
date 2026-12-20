#!/usr/bin/env bash
# Usage: dispdump.sh TAG  -> /var/tmp/disp-TAG (diff two dumps with kmsdiff.py)
# Snapshot of the display path, for diffing healthy vs restored: dispdump.sh <tag>
T=${1:?tag}; O=/var/tmp/disp-$T; sudo rm -rf $O; sudo mkdir -p $O; D=/sys/kernel/debug/dri/1
sudo sh -c "cat $D/kms > $O/kms.txt 2>&1; cat $D/state > $O/state.txt; cat $D/eDP-1/dp_debug > $O/dp_debug.txt 2>&1
cat /sys/kernel/debug/clk/clk_summary > $O/clk.txt; cat /sys/kernel/debug/pwm > $O/pwm.txt
for b in /sys/class/backlight/*; do echo \$b \$(cat \$b/brightness) \$(cat \$b/bl_power) \$(cat \$b/actual_brightness); done > $O/backlight.txt
cat /sys/class/drm/card1-eDP-1/{status,enabled,dpms} > $O/connector.txt; cat /sys/class/tty/tty0/active >> $O/connector.txt
cat /sys/kernel/debug/regulator/regulator_summary > $O/regulators.txt 2>&1
dmesg | tail -60 > $O/dmesg-tail.txt"
# panel DPCD over each AUX channel (only the eDP one answers with a sane rev)
for a in /dev/drm_dp_aux*; do
  for off in 0 256 512 1536 1792; do  # 0x000 caps, 0x100 link cfg, 0x200 status, 0x600 power, 0x700 eDP
    echo "== $a 0x$(printf %03x $off)"; sudo dd if=$a bs=1 skip=$off count=16 status=none 2>/dev/null | od -An -tx1
  done
done > /tmp/dpcd.txt 2>&1; sudo cp /tmp/dpcd.txt $O/dpcd.txt
sudo chmod -R a+r $O; echo "$O: $(ls $O | wc -l) files, kms $(wc -l < $O/kms.txt) lines"
