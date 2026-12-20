#!/usr/bin/env bash
# T7 — PCIe idle A/B: ASPM L1.2 on vs off, plus a powersupersave sanity phase.
#
# Run ON THE LAPTOP as root, with the charger UNPLUGGED and the battery discharging.
#   DUR=300 OUT=/tmp/t7-ab.txt sudo ./t7-pcie-idle-ab.sh
#
# Nothing is written except the ASPM knobs, and they are restored on exit (trap).
# Background: notes/test-t7-pcie-aspm.md.
set -euo pipefail

DUR=${DUR:-300}
OUT=${OUT:-/tmp/t7-pcie-idle-ab.txt}
BAT=/sys/class/power_supply/qcom-battmgr-bat
POL=/sys/module/pcie_aspm/parameters/policy
# endpoints whose link/l1_2_aspm is the switch (root port shares the same link state)
EPS=(0004:01:00.0 0006:01:00.0)

log() { echo "$*" | tee -a "$OUT"; }

restore() {
  for e in "${EPS[@]}"; do
    f=/sys/bus/pci/devices/$e/link/l1_2_aspm
    [ -w "$f" ] && echo 1 >"$f" 2>/dev/null || true
  done
  echo default >"$POL" 2>/dev/null || true
  log "restored: policy=$(tr -d '\n' <"$POL")  l1_2_aspm=$(for e in "${EPS[@]}"; do printf '%s ' "$(cat /sys/bus/pci/devices/$e/link/l1_2_aspm 2>/dev/null)"; done)"
}
trap restore EXIT INT TERM

snapshot() {
  log "-- policy: $(tr -d '\n' <"$POL")"
  log "-- backlight=$(cat /sys/class/backlight/*/brightness 2>/dev/null | tr '\n' ' ')  dp=$(grep -l ^connected /sys/class/drm/card*-DP-*/status 2>/dev/null | tr '\n' ' ')  hdmi=$(grep -l ^connected /sys/class/drm/card*-HDMI-*/status 2>/dev/null | tr '\n' ' ')"
  log "-- loadavg=$(cut -d' ' -f1-3 /proc/loadavg)"
  for e in "${EPS[@]}"; do
    log "-- $e $(lspci -vv -s "$e" | grep -E 'LnkCtl:|L1SubCtl1:' | sed 's/^\t\+//' | tr '\n' ' ')"
  done
}

sample() { # $1 = label
  local label=$1 p n=0 sum=0 min=999999999 max=0 t0 e0 e1
  e0=$(cat "$BAT/energy_now")
  t0=$(date +%s)
  log "== $label: sampling ${DUR}s"
  while [ $(( $(date +%s) - t0 )) -lt "$DUR" ]; do
    p=$(cat "$BAT/power_now")
    if [ "$p" -le 0 ]; then
      log "!! $label: power_now=$p (on AC / full / no gauge) — measurement INVALID, aborting"
      return 1
    fi
    n=$((n + 1)); sum=$((sum + p))
    [ "$p" -lt "$min" ] && min=$p
    [ "$p" -gt "$max" ] && max=$p
    sleep 1
  done
  e1=$(cat "$BAT/energy_now")
  log "$(awk -v l="$label" -v n="$n" -v s="$sum" -v mn="$min" -v mx="$max" \
        -v de="$((e1 - e0))" 'BEGIN{printf "%s: n=%d mean=%.3f W min=%.3f max=%.3f energy_delta=%.1f mWh", l, n, s/n/1e6, mn/1e6, mx/1e6, de/1000}')"
}

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -w "$POL" ] || { echo "$POL not writable (CONFIG_PCIEASPM off?)" >&2; exit 1; }

log "### T7 PCIe idle A/B — $(date -Is) — DUR=${DUR}s"
snapshot

# Phase A: current default (L1 + L1.2, what the firmware set)
sample A_default

# Phase B: L1.2 off on both links (L1 only) — the only meaningful power lever here
for e in "${EPS[@]}"; do echo 0 >"/sys/bus/pci/devices/$e/link/l1_2_aspm"; done
snapshot
sample B_l1_2_off
for e in "${EPS[@]}"; do echo 1 >"/sys/bus/pci/devices/$e/link/l1_2_aspm"; done

# Phase C: powersupersave — must be register-identical to A (sanity)
echo powersupersave >"$POL"
snapshot
sample C_supersave
echo default >"$POL"

snapshot
log "### done — compare mean(A) with mean(B); see notes/test-t7-pcie-aspm.md §6"
