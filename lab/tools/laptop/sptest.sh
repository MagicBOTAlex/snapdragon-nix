#!/usr/bin/env bash
# sptest.sh [FWDIR]  - open the speaker graph with digital silence and the amplifiers off,
# and report what the DSP said. Used to validate a topology (e.g. one with the speaker
# protection module) without producing sound.
#
#   FWDIR: directory with qcom/x1e80100/X1E80100-ACER-Aspire-14-AI-tplg.bin to load
#          instead of the system one (firmware_class.path is pointed there only for the
#          sound card rebind). Empty = rebind with the system topology.
#
# Silence is guaranteed four ways: the input is /dev/zero, WSA RX0/RX1 digital mute on and
# volume 0, both WSA884x DACs off, PA volume 0. PipeWire is stopped for the test and
# restarted afterwards. Must run as the desktop user (uses sudo for the root steps).
set -u
FW=${1:-}
U=$(id -u); export XDG_RUNTIME_DIR=/run/user/$U DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$U/bus
UCM=$(systemctl --user show-environment | sed -n 's/^ALSA_CONFIG_UCM2=//p')
O=/var/tmp/sptest-$(date +%H%M%S); mkdir -p $O
log() { echo "$*" | tee -a $O/summary.txt; }

systemctl --user stop pipewire.socket pipewire-pulse.socket pipewire pipewire-pulse wireplumber 2>/dev/null
sleep 1
old=$(cat /sys/module/firmware_class/parameters/path)
mark=$(sudo dmesg | tail -1 | grep -o '^\[ *[0-9.]*\]')
[ -n "$FW" ] && sudo sh -c "echo -n $FW > /sys/module/firmware_class/parameters/path"
sudo sh -c 'echo sound > /sys/bus/platform/drivers/snd-x1e80100/unbind'; sleep 1
sudo sh -c 'echo sound > /sys/bus/platform/drivers/snd-x1e80100/bind'; sleep 3
sudo sh -c "echo -n $old > /sys/module/firmware_class/parameters/path"
cat /proc/asound/cards > $O/cards.txt
log "topology: ${FW:-system}; card: $(grep -c X1E80100 $O/cards.txt) present"

ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _enadev Speaker > $O/ucm.txt 2>&1
# the FE -> BE route is not part of the UCM device sequence
amixer -c0 controls | grep -o "name='[A-Z0-9_]* Audio Mixer MultiMedia1'" | sed "s/^name='//;s/'$//" |
  while read -r c; do amixer -c0 -q cset name="$c" off,off; done
amixer -c0 -q cset name='WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia1' on,on
log "MM1 routes on: $(amixer -c0 contents | grep -A2 "Audio Mixer MultiMedia1'" | grep -B2 'values=on' | grep -o "name='[^']*'" | tr '\n' ' ')"
for c in 'SpkrLeft DAC Switch' 'SpkrRight DAC Switch'; do amixer -c0 -q cset name="$c" off; done
for c in 'SpkrLeft PA Volume' 'SpkrRight PA Volume' 'WSA WSA_RX0 Digital Volume' 'WSA WSA_RX1 Digital Volume'; do amixer -c0 -q cset name="$c" 0; done
for c in 'WSA WSA_RX0 Digital Mute' 'WSA WSA_RX1 Digital Mute'; do amixer -c0 -q cset name="$c" 1 2>/dev/null || amixer -c0 -q cset name="$c" on; done
amixer -c0 contents > $O/mixer.txt 2>&1
log "mutes: $(for c in 'SpkrLeft DAC Switch' 'SpkrRight DAC Switch' 'SpkrLeft PA Volume' 'WSA WSA_RX0 Digital Mute'; do amixer -c0 cget name="$c" | grep ': values' | tr -d ' '; done | tr '\n' ' ')"

if [ "${CAPTURE:-0}" = 1 ]; then
  ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _enadev Mic >> $O/ucm.txt 2>&1
  amixer -c0 -q cset name='MultiMedia3 Mixer TX_CODEC_DMA_TX_3' off
  amixer -c0 -q cset name='MultiMedia3 Mixer VA_CODEC_DMA_TX_0' on
  timeout -s KILL 12 arecord -D hw:0,2 -f S16_LE -r 48000 -c 2 -d 5 $O/cap.wav > $O/arecord.txt 2>&1 &
  CP=$!; sleep 1
fi
timeout -s KILL 15 aplay -D hw:0,0 -f S16_LE -r 48000 -c 2 -d 3 /dev/zero > $O/aplay.txt 2>&1
log "aplay rc=$?  $(tr '\n' ' ' < $O/aplay.txt | cut -c1-160)"
if [ "${CAPTURE:-0}" = 1 ]; then
  wait $CP; log "arecord rc=$?  $(tr '\n' ' ' < $O/arecord.txt | cut -c1-160) bytes=$(stat -c %s $O/cap.wav 2>/dev/null)"
  amixer -c0 -q cset name='MultiMedia3 Mixer VA_CODEC_DMA_TX_0' off
  ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _disdev Mic >> $O/ucm.txt 2>&1
fi

amixer -c0 -q cset name='WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia1' off,off
ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _disdev Speaker >> $O/ucm.txt 2>&1
sudo dmesg | awk -v m="$mark" 'f{print} index($0,m)==1{f=1}' > $O/dmesg.txt
grep -i -E 'q6apm|audioreach|apm|gpr|error|fail|topology|tplg|Widget type' $O/dmesg.txt | tail -30 | tee -a $O/summary.txt
systemctl --user start pipewire.socket pipewire-pulse.socket wireplumber pipewire 2>/dev/null
log "results in $O"
