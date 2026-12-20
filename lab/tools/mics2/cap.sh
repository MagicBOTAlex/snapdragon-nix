#!/bin/sh
# usage: cap.sh MUX0 MUX1 name [speech]
A=$1; B=$2; N=$3; S=$4
mkdir -p /tmp/mics2
setm() { amixer -q -c0 cset name='VA DMIC MUX0' $A; amixer -q -c0 cset name='VA DMIC MUX1' $B; }
setm
if [ -n "$S" ]; then
  ( sleep 2; sudo -u sddm XDG_RUNTIME_DIR=/run/user/175 pw-play --target speaker_protect_in --volume 0.3 /tmp/say.wav ) &
  ( i=0; while [ $i -lt 50 ]; do setm; sleep 0.2; i=$((i+1)); done ) &
  arecord -q -D hw:0,3 -c2 -r48000 -f S16_LE -d 10 /tmp/mics2/$N.wav
  wait
else
  arecord -q -D hw:0,3 -c2 -r48000 -f S16_LE -d 5 /tmp/mics2/$N.wav
fi
echo "$N $(amixer -c0 cget name='VA DMIC MUX0' | grep ': values') $(amixer -c0 cget name='VA DMIC MUX1' | grep ': values')"
