#!/usr/bin/env bash
# hdmiforce.sh  - link-train the HDMI bridge's DP receiver with no monitor attached
# (needs patch 2655, debugfs <connector>/force_hpd). Reports the bridge DPCD, the link
# the source configured (0x100..) and the per-lane CR/EQ/symbol lock (0x202-0x203),
# plus msm_dp's link-training log. Run once per PHY lane order (normal boot entry and
# "hdmi-lanes-normal") and compare.
set -u
U=$(id -u); export XDG_RUNTIME_DIR=/run/user/$U WAYLAND_DISPLAY=wayland-0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$U/bus
D=/sys/kernel/debug/dri/1/HDMI-A-1; A=/dev/drm_dp_aux3; O=/var/tmp/hdmiforce-$(date +%H%M%S); mkdir -p $O
dpcd() { sudo dd if=$A bs=1 skip=$(( $1 )) count=$2 status=none 2>/dev/null | od -An -tx1 | tr -s ' '; }
sudo sh -c 'echo 0x106 > /sys/module/drm/parameters/debug'; m=$(sudo dmesg | tail -1 | grep -o '^\[ *[0-9.]*\]')
echo "lanes in DT: $(od -An -tx1 /proc/device-tree/soc@0/phy@fdf000/ports/port@0/endpoint@0/data-lanes | tr -s " ")" | tee $O/summary.txt
sudo sh -c "echo 1 > $D/force_hpd"; sleep 4
echo "after force_hpd: status=$(cat /sys/class/drm/card1-HDMI-A-1/status) modes=$(head -2 /sys/class/drm/card1-HDMI-A-1/modes | tr '\n' ' ')" | tee -a $O/summary.txt
echo "DPCD caps 0x000: $(dpcd 0 16)" | tee -a $O/summary.txt
echo "branch 0x080: $(dpcd 0x80 4)  OUI/ID 0x500: $(dpcd 0x500 12)" | tee -a $O/summary.txt
kscreen-doctor -o 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'Output|Modes' > $O/kscreen.txt
kscreen-doctor output.HDMI-A-1.enable > $O/enable.txt 2>&1; sleep 8
echo "link cfg 0x100: $(dpcd 0x100 4)   lane status 0x202: $(dpcd 0x202 6)" | tee -a $O/summary.txt
sudo dmesg | awk -v m="$m" 'f{print} index($0,m)==1{f=1}' > $O/dmesg.txt
grep -i -E 'link train|training|lane|cr_|eq_|tps|failed|link rate|rate =' $O/dmesg.txt | grep -i -v 'aea0000\|edp' | tail -20 | tee -a $O/summary.txt
kscreen-doctor output.HDMI-A-1.disable >/dev/null 2>&1; sleep 2
sudo sh -c "echo 0 > $D/force_hpd"; sudo sh -c 'echo 0 > /sys/module/drm/parameters/debug'
echo "results in $O" | tee -a $O/summary.txt
