#!/usr/bin/env bash
# Watch the mic-mute / airplane keys and LEDs for N seconds (root). Logs key events from
# every 1025:174B input node, rfkill changes, the default source mute and both LEDs.
#   ledwatch.sh [SECONDS]   -> stdout
N=${1:-60}; U=$(id -u botsnap)
E=$(ls -d /nix/store/*-evtest-*/bin/evtest 2>/dev/null | head -1)
for ev in /sys/class/input/event*; do
  grep -q '1025' $ev/device/id/vendor 2>/dev/null && grep -qi '174b' $ev/device/id/product &&
    { n=$(cat $ev/device/name); timeout $N $E /dev/input/$(basename $ev) 2>/dev/null | grep --line-buffered 'EV_KEY\|EV_SW' | sed -u "s|^|[$n] |" & }
done
timeout $N rfkill event | sed -u 's/^/[rfkill] /' &
end=$((SECONDS+N)); last=""
while [ $SECONDS -lt $end ]; do
  s="mic=$(sudo -u botsnap XDG_RUNTIME_DIR=/run/user/$U pactl get-source-mute @DEFAULT_SOURCE@ 2>/dev/null | awk '{print $2}') micLED=$(cat /sys/class/leds/platform::micmute/brightness) airLED=$(cat /sys/class/leds/platform::airplane/brightness) rfkill=$(rfkill -n -o SOFT | tr '\n' ,)"
  [ "$s" != "$last" ] && echo "$(date +%T) $s" && last=$s
  sleep 0.3
done; wait
