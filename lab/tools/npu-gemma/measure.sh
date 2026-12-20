#!/usr/bin/env bash
# measure.sh <label> <command...>
# Samples peak RSS, average CPU% (utime+stime) and battery power while <command> runs.
set -u
label="$1"; shift
batt=/sys/class/power_supply/qcom-battmgr-bat
"$@" &
pid=$!
t0=$(date +%s%N)
peak_kb=0
pw_sum=0; pw_n=0; pw_max=0
clk=$(getconf CLK_TCK)
last_u=0; last_s=0
while kill -0 "$pid" 2>/dev/null; do
  if [ -r /proc/$pid/status ]; then
    rss=$(awk '/VmRSS/{print $2}' /proc/$pid/status 2>/dev/null)
    [ -n "${rss:-}" ] && [ "$rss" -gt "$peak_kb" ] && peak_kb=$rss
    if [ -r /proc/$pid/stat ]; then
      read -r u s < <(awk '{print $14, $15}' /proc/$pid/stat 2>/dev/null)
      [ -n "${u:-}" ] && last_u=$u && last_s=$s
    fi
  fi
  p=$(cat "$batt/power_now" 2>/dev/null || echo 0)
  pw_sum=$((pw_sum + p)); pw_n=$((pw_n + 1))
  [ "$p" -gt "$pw_max" ] && pw_max=$p
  sleep 0.5
done
wait "$pid"; rc=$?
t1=$(date +%s%N)
elapsed_ms=$(( (t1 - t0) / 1000000 ))
cpu_ms=$(( (last_u + last_s) * 1000 / clk ))
if [ "$elapsed_ms" -gt 0 ]; then
  cpu_pct=$(( cpu_ms * 100 / elapsed_ms ))
else
  cpu_pct=0
fi
avg_pw=0
[ "$pw_n" -gt 0 ] && avg_pw=$(( pw_sum / pw_n ))
echo "MEASURE label=$label rc=$rc wall_s=$((elapsed_ms/1000)).$((elapsed_ms%1000)) cpu_pct=$cpu_pct peak_rss_kb=$peak_kb batt_power_avg_uw=$avg_pw batt_power_max_uw=$pw_max samples=$pw_n"
