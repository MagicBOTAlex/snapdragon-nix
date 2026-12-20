#!/usr/bin/env bash
# Acer/Compal EC RAM over I2C (bus 2, address 0x70), the protocol from
# pkgs/acer-aspire-ai-ec (same as lenovo-yoga-slim7x-gen11-ec): request
# `02 B0 reg 0 0 0`, wait, then `01` + read 6 (first byte = value). Root.
#   ecram.sh rd REG...        read registers (each read twice, must match)
#   ecram.sh dump [FROM TO]   read a range (default 0x00-0x8f, skips the live 0x90-0xb1)
#   ecram.sh wr REG VAL       write one register (`02 B1 reg val 0 0`) and read it back
# The acer_aspire_ai_ec driver stays bound (-f); its 1 Hz feed only touches 0xb0/0xb1.
T=${I2CTRANSFER:-$(ls -d /nix/store/*-i2c-tools-*/bin/i2ctransfer 2>/dev/null | head -1)}
[ -x "$T" ] || T=$(nix build --no-link --print-out-paths nixpkgs#i2c-tools)/bin/i2ctransfer
rd1() {
  $T -f -y 2 w6@0x70 0x02 0xb0 $(( $1 )) 0 0 0 >/dev/null || return 1
  sleep 0.003
  $T -f -y 2 w1@0x70 0x01 r6@0x70
}
rd() {
  local a b
  for _ in 1 2 3; do
    a=$(rd1 "$1") && b=$(rd1 "$1") && [ "$a" = "$b" ] && { echo "${a%% *}"; return; }
  done
  echo "??"
}
case "$1" in
  rd) shift; for r; do printf '%02x %s\n' $(( r )) "$(rd $r)"; done ;;
  dump) for r in $(seq $(( ${2:-0} )) $(( ${3:-0x8f} ))); do printf '%02x %s\n' $r "$(rd $r)"; done ;;
  wr) $T -f -y 2 w6@0x70 0x02 0xb1 $(( $2 )) $(( $3 )) 0 0; sleep 0.01
      printf '%02x %s (wrote %#x)\n' $(( $2 )) "$(rd $2)" $(( $3 )) ;;
  *) sed -n '2,8p' "$0"; exit 1 ;;
esac
