#!/usr/bin/env bash
# hdmicap.sh [SECONDS]  - capture everything about one HDMI plug-in.
#
# Run it, then plug the HDMI cable within a few seconds and leave it in.
# It records for SECONDS (default 40) and writes /var/tmp/hdmicap-<time>.tgz.
#
# What it collects (HDMI = DP2 controller ae9a000 -> QMP PHY fdf000 -> DP-to-HDMI
# bridge -> HDMI-A-1; hotplug is the DP2 controller's own HPD, msm_mdss irq 14):
#   - kernel log with drm.debug = DRIVER|KMS|DP (0x106) for the whole window
#   - every second: connector status/enabled/modes, DP2 + HPD irq counts,
#     CPU load, and the DP debugfs state of HDMI-A-1
#   - KWin / kscreen / plasmashell journal lines for the window
#   - DPCD of every AUX channel at the end (link status 0x200-0x207 says
#     whether clock recovery / channel EQ locked per lane)
#   - kms / state debugfs and the DP clocks at the end
# The drm.debug level is restored afterwards.
set -u
T=${1:-40}
O=/var/tmp/hdmicap-$(date +%H%M%S)
sudo mkdir -p "$O"
D=/sys/kernel/debug/dri/1
C=/sys/class/drm/card1-HDMI-A-1
old_dbg=$(cat /sys/module/drm/parameters/debug)
since=$(date '+%Y-%m-%d %H:%M:%S')

sudo sh -c "echo 0x106 > /sys/module/drm/parameters/debug"
trap 'sudo sh -c "echo $old_dbg > /sys/module/drm/parameters/debug"' EXIT

sudo sh -c "cat $D/kms > $O/kms-before.txt 2>&1; cat $D/state > $O/state-before.txt 2>&1"
echo "recording ${T}s -> $O ; plug the HDMI cable now"

for i in $(seq 1 "$T"); do
  {
    echo "=== t=$i $(date +%T.%N | cut -c1-12)"
    echo "status=$(cat $C/status) enabled=$(cat $C/enabled) modes=$(wc -l < $C/modes)"
    grep -E 'dp_display_isr|dp_hs_phy|DP_EXT' /proc/interrupts | awk '{s=0; for(k=2;k<=9;k++) s+=$k; print $1, s, $NF}' | tr '\n' ';'; echo
    head -1 /proc/loadavg
    top -b -n1 -o %CPU | sed -n '8,12p'
    sudo cat $D/HDMI-A-1/dp_debug 2>/dev/null | tr '\n' ' '; echo
  } >> /tmp/hdmicap-poll.txt
  sleep 1
done
sudo mv /tmp/hdmicap-poll.txt "$O/poll.txt"

sudo sh -c "dmesg > $O/dmesg.txt; cat $D/kms > $O/kms-after.txt 2>&1; cat $D/state > $O/state-after.txt 2>&1
cat $C/modes > $O/hdmi-modes.txt 2>&1; cat $C/edid > $O/hdmi-edid.bin 2>/dev/null
grep -i -E 'dp|disp_cc|mdss' /sys/kernel/debug/clk/clk_summary > $O/clk-dp.txt 2>&1"
sudo journalctl --no-pager -o short-precise --since "$since" > "$O/journal.txt" 2>&1
for a in /dev/drm_dp_aux*; do
  for off in 0 256 512 1536; do  # caps, link config, link/lane status, power state
    echo "== $a 0x$(printf %03x $off)"; sudo dd if="$a" bs=1 skip=$off count=16 status=none 2>/dev/null | od -An -tx1
  done
done > /tmp/hdmicap-dpcd.txt 2>&1; sudo mv /tmp/hdmicap-dpcd.txt "$O/dpcd.txt"
command -v kscreen-doctor >/dev/null && kscreen-doctor -o > "$O/kscreen.txt" 2>&1
sudo tar -C /var/tmp -czf "$O.tgz" "$(basename "$O")" && sudo chmod a+r "$O.tgz"
echo "done: $O.tgz"
