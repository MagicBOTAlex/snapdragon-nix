#!/usr/bin/env bash
# Log every EC RAM byte that changes, for SECS seconds: ecwatch.sh SECS   (root)
# Skips the fan/thermal block 0x90-0xb1 (changes all the time). Output: time reg old new.
D=$(dirname "$0"); end=$(( $(date +%s) + ${1:-180} ))
declare -A prev
while [ $(date +%s) -lt $end ]; do
  for r in $(seq 0 143) $(seq 178 255); do
    v=$("$D/ecram.sh" rd $r | cut -d' ' -f2)
    [ "$v" = "??" ] && continue
    if [ -n "${prev[$r]}" ] && [ "${prev[$r]}" != "$v" ]; then
      printf '%s %02x %s -> %s\n' "$(date +%T)" $r "${prev[$r]}" "$v"
    fi
    prev[$r]=$v
  done
done
echo "$(date +%T) done"
