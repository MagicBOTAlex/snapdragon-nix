#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# vi-lowvol-check.sh - OWNER PRESENT ONLY. Plays a quiet 1 kHz tone ladder on the speakers
# (direct ALSA, PipeWire stopped, so the HP + limiter is NOT in the path) and captures the
# WSA884x V/I feedback during each step. Boot entry: spk-protect.
#
#   ssh botsnap env LEVELS="41 51 61" bash -s < vi-lowvol-check.sh
#
# LEVELS: WSA RX digital volume steps (84 = 0 dB, our cap 81 = -3 dB). Default "41 51 61"
#   (-43/-33/-23 dB). PA: SpkrLeft/Right PA Volume (0 = -9 dB, cap 6 = 0 dB), default 0.
# TONE_DBFS: tone level, default -20. FREQ: default 1000. SECS per step: default 5.
# Hard limits (the script refuses anything else): LEVELS <= 81, PA <= 6, TONE_DBFS <= -12,
# FREQ 400..4000 Hz, SECS <= 20.
# Emergency stop from the desktop:
#   ssh botsnap 'pkill -x aplay; pkill -x arecord; amixer -c0 -q cset name="WSA WSA_RX0 Digital Mute" 1; amixer -c0 -q cset name="WSA WSA_RX1 Digital Mute" 1'
set -u
LEVELS=${LEVELS:-41 51 61}; PA=${PA:-0}; TONE_DBFS=${TONE_DBFS:--20}; FREQ=${FREQ:-1000}; SECS=${SECS:-5}
for l in $LEVELS; do [ "$l" -ge 0 ] && [ "$l" -le 81 ] || { echo "level $l out of 0..81"; exit 2; }; done
[ "$PA" -ge 0 ] && [ "$PA" -le 6 ] || { echo "PA $PA out of 0..6"; exit 2; }
[ "$TONE_DBFS" -le -12 ] || { echo "TONE_DBFS $TONE_DBFS > -12"; exit 2; }
[ "$FREQ" -ge 400 ] && [ "$FREQ" -le 4000 ] || { echo "FREQ $FREQ out of 400..4000"; exit 2; }
[ "$SECS" -ge 2 ] && [ "$SECS" -le 20 ] || { echo "SECS $SECS out of 2..20"; exit 2; }
U=$(id -u); export XDG_RUNTIME_DIR=/run/user/$U DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$U/bus
UCM=$(systemctl --user show-environment | sed -n 's/^ALSA_CONFIG_UCM2=//p')
O=/var/tmp/vilow-$(date +%H%M%S); mkdir -p "$O"
log() { echo "$*" | tee -a "$O/summary.txt"; }
mark=$(sudo dmesg | tail -1 | grep -o '^\[ *[0-9.]*\]')
mute() { for c in 'WSA WSA_RX0 Digital Mute' 'WSA WSA_RX1 Digital Mute'; do amixer -c0 -q cset name="$c" 1 2>/dev/null || amixer -c0 -q cset name="$c" on; done; }
cleanup() {
	pkill -x arecord; pkill -x aplay; mute
	ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _disdev Speaker >> "$O/ucm.txt" 2>&1
	systemctl --user start pipewire.socket pipewire-pulse.socket wireplumber pipewire 2>/dev/null
	sudo dmesg | awk -v m="$mark" 'f{print} index($0,m)==1{f=1}' > "$O/dmesg.txt"
	grep -iE 'q6apm|apm|gpr|remoteproc|fatal|wsa884x|soundwire|clash|parity|port' "$O/dmesg.txt" | tail -30 | sed 's/^/  dmesg: /' | tee -a "$O/summary.txt"
	log "results in $O"
}
trap cleanup EXIT

# Tone: S16 stereo WAV, 20 ms fades, SECS + 1 s long.
python3 -I - "$O/tone.wav" "$FREQ" "$TONE_DBFS" "$((SECS + 1))" <<'EOF'
import math, struct, sys, wave
path, f, dbfs, secs = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
sr, a = 48000, 32767 * 10 ** (dbfs / 20)  # peak level in dBFS
n, fade = int(sr * secs), int(sr * 0.02)
w = wave.open(path, 'wb'); w.setnchannels(2); w.setsampwidth(2); w.setframerate(sr)
fr = bytearray()
for k in range(n):
    g = min(1.0, k / fade, (n - 1 - k) / fade)
    s = int(a * g * math.sin(2 * math.pi * f * k / sr))
    fr += struct.pack('<hh', s, s)
w.writeframes(bytes(fr)); w.close()
EOF

sudo systemctl stop spkr-vi-feedback 2>/dev/null
systemctl --user stop pipewire.socket pipewire-pulse.socket pipewire pipewire-pulse wireplumber 2>/dev/null; sleep 1
ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _enadev Speaker > "$O/ucm.txt" 2>&1
mute
for c in 'SpkrLeft PA Volume' 'SpkrRight PA Volume'; do amixer -c0 -q cset name="$c" "$PA"; done
for c in 'WSA WSA_AIF_VI Mixer WSA_SPKR_VI_1' 'WSA WSA_AIF_VI Mixer WSA_SPKR_VI_2' 'MultiMedia5 Mixer WSA_CODEC_DMA_TX_0'; do amixer -c0 -q cset name="$c" 1; done
# FE -> BE route (not part of the UCM device sequence)
amixer -c0 -q cset name='WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia2' on,on
log "route MM2 -> WSA RX0: $(amixer -c0 cget name='WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia2' | sed -n 's/.*: values=//p')"
log "== $(date) tone ${FREQ} Hz ${TONE_DBFS} dBFS, PA $PA, levels: $LEVELS, ${SECS} s each"
for l in $LEVELS; do
	for c in 'WSA WSA_RX0 Digital Volume' 'WSA WSA_RX1 Digital Volume'; do amixer -c0 -q cset name="$c" "$l"; done
	for c in 'WSA WSA_RX0 Digital Mute' 'WSA WSA_RX1 Digital Mute'; do amixer -c0 -q cset name="$c" 0 2>/dev/null || amixer -c0 -q cset name="$c" off; done
	timeout -s KILL $((SECS + 6)) aplay -q -D hw:0,1 "$O/tone.wav" > "$O/aplay-$l.txt" 2>&1 &
	ap=$!
	for i in $(seq 1 25); do grep -q '^state: RUNNING' /proc/asound/card0/pcm1p/sub0/status && break; sleep 0.1; done
	if ! grep -q '^state: RUNNING' /proc/asound/card0/pcm1p/sub0/status; then log "level $l: speaker PCM not RUNNING, stop"; exit 1; fi
	sleep 0.3
	timeout -s KILL $((SECS + 4)) arecord -q -D hw:0,4 -f S32_LE -r 48000 -c 2 -d $((SECS - 1)) -t raw "$O/vi-$l.raw" > "$O/arecord-$l.txt" 2>&1
	rc=$?
	wait $ap; mute
	nz=$(od -An -v -tx4 "$O/vi-$l.raw" 2>/dev/null | tr ' ' '\n' | grep -cvE '^(80008000|00000000|)$')
	log "level $l: arecord rc=$rc bytes=$(stat -c %s "$O/vi-$l.raw" 2>/dev/null) live words=$nz amps=$(cat /sys/bus/soundwire/devices/sdw:1:0:0217:0204:00:*/status | tr '\n' ' ')adsp=$(cat /sys/class/remoteproc/remoteproc0/state)"
	[ "$(cat /sys/class/remoteproc/remoteproc0/state)" = running ] || { log "ADSP not running, stop"; exit 1; }
	[ "$nz" -gt 0 ] || { log "no V/I data at level $l: protection would be blind, stop before going louder"; exit 1; }
	sleep 1
done
