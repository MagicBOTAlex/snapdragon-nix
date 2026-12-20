#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# vi-silent-check.sh - checks of the spk-protect boot entry that make no sound.
# Run on the laptop as the desktop user (sudo for the root reads/steps), from the desktop:
#   ssh botsnap env STAGE=static  bash -s < vi-silent-check.sh   # read-only
#   ssh botsnap env STAGE=service bash -s < vi-silent-check.sh   # + service idle run (mixer routes only)
#   ssh botsnap env STAGE=profile bash -s < vi-silent-check.sh   # + PipeWire card profile off/on, no stream
#   ssh botsnap env STAGE=graph   bash -s < vi-silent-check.sh   # + silent speaker graph + V/I capture
# Stages are cumulative. Results in /var/tmp/vicheck-<time>/ (summary.txt, dmesg.txt, vi.raw).
#
# STAGE=graph opens the speaker graph with /dev/zero and WSA RX0/RX1 digital mute on,
# digital volume 0, both WSA884x DACs off, PA volume 0 (as lab/tools/laptop/sptest.sh), then,
# only once the speaker PCM is RUNNING, captures V/I on hw:0,4 for 2 s. Order matters:
# x1e-speakers found that starting the VI graph before the playback graph hangs the APM.
# Risk: SP_VI behind a real (but idle) VI stream with the SP_VI -> SP control link live. Our
# stand-in test (gen 93) crashed the ADSP and once took the system down. Boot the entry as a
# one-shot so a crash reboot lands in the default generation.
set -u
STAGE=${STAGE:-static}
case $STAGE in static) S=0 ;; service) S=1 ;; profile) S=2 ;; graph) S=3 ;; *) echo "bad STAGE"; exit 2 ;; esac
U=$(id -u); export XDG_RUNTIME_DIR=/run/user/$U DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$U/bus
UCM=$(systemctl --user show-environment | sed -n 's/^ALSA_CONFIG_UCM2=//p')
CARD=X1E80100-ACER-Aspire-14-AI
O=/var/tmp/vicheck-$(date +%H%M%S); mkdir -p "$O"
log() { echo "$*" | tee -a "$O/summary.txt"; }
ok() { log "  ok   $*"; }
bad() { log "  FAIL $*"; FAILS=$((FAILS + 1)); }
FAILS=0
mark=$(sudo dmesg | tail -1 | grep -o '^\[ *[0-9.]*\]')
st() { tr '\n' ' ' < "/proc/asound/card0/pcm$1/sub0/status" 2>/dev/null; }

log "== static ($(date), $(readlink /run/current-system))"
[ -d /proc/device-tree/sound/wsa-vi-dai-link ] && ok "DT: wsa-vi-dai-link ($(tr -d '\0' < /proc/device-tree/sound/wsa-vi-dai-link/link-name))" || bad "DT: no wsa-vi-dai-link (overlay not applied)"
c=$(od -An -tx1 /proc/device-tree/soc@0/soundwire@6b10000/speaker@0,0/'#sound-dai-cells' | tr -d ' \n')
[ "$c" = 00000001 ] && ok "DT: left_spkr #sound-dai-cells 1" || bad "DT: left_spkr #sound-dai-cells $c"
p=$(od -An -tx1 /proc/device-tree/soc@0/soundwire@6b10000/qcom,ports-block-pack-mode | tr -s ' ')
[ "$p" = " 00 01 01 00 01 01 00 00 00 00 00 00 00" ] && ok "DT: swr0 block-pack-mode$p" || bad "DT: swr0 block-pack-mode$p"
cat /proc/asound/pcm > "$O/pcm.txt"
grep -q '^00-04: MultiMedia5 Capture' "$O/pcm.txt" && ok "PCM hw:0,4 = MultiMedia5 Capture" || bad "no MultiMedia5 Capture at hw:0,4: $(tr '\n' '|' < "$O/pcm.txt")"
grep -q '^00-01: MultiMedia2 Playback' "$O/pcm.txt" && ok "PCM hw:0,1 = MultiMedia2 Playback" || bad "hw:0,1 is not MultiMedia2"
amixer -c0 controls > "$O/controls.txt"
for n in 'MultiMedia5 Mixer WSA_CODEC_DMA_TX_0' 'WSA WSA_AIF_VI Mixer WSA_SPKR_VI_1' 'WSA WSA_AIF_VI Mixer WSA_SPKR_VI_2' 'SpkrLeft VISENSE Switch'; do
	grep -q "name='$n'" "$O/controls.txt" && ok "control '$n' = $(amixer -c0 cget name="$n" | sed -n 's/.*: values=//p')" || bad "control '$n' missing"
done
sudo sh -c "ls '/sys/kernel/debug/asoc/$CARD/sdw:1:0:0217:0204:00:0/dapm/'" > "$O/dapm-left.txt" 2>&1
grep -q 'VI OUT' "$O/dapm-left.txt" && ok "DAPM: SpkrLeft VI OUT widget (kernel/0002)" || bad "DAPM: no VI OUT widget: $(tr '\n' '|' < "$O/dapm-left.txt")"
for s in /sys/bus/soundwire/devices/sdw:1:0:0217:0204:00:*; do log "  amp ${s##*:}: $(cat "$s/status") rpm=$(cat "$s/power/runtime_status")"; done
log "  adsp: $(cat /sys/class/remoteproc/remoteproc0/state)"
f=/run/current-system/firmware/lib/firmware/qcom/x1e80100/$CARD-tplg.bin
for x in "$f" "$f.zst" "$f.xz"; do [ -e "$x" ] && log "  topology $x sha256 $(case $x in *.zst) zstd -dc "$x" ;; *.xz) xz -dc "$x" ;; *) cat "$x" ;; esac | sha256sum | cut -c1-16)"; done
pw-cli ls Node 2>/dev/null | grep -c 'pcmC0D4\|hw:0,4' | { read -r k; [ "$k" = 0 ] && ok "PipeWire has no node on hw:0,4" || bad "PipeWire opened hw:0,4 ($k nodes)"; }
log "  pcm4c: $(st 4c)"
log "  service: enabled=$(systemctl is-enabled spkr-vi-feedback 2>&1) active=$(systemctl is-active spkr-vi-feedback 2>&1)"
log "  default sink: $(pactl get-default-sink 2>&1); profile: $(pactl list cards | sed -n 's/^[[:space:]]*Active Profile: //p')"

if [ $S -ge 1 ]; then
	log "== service idle run (no playback: must not open hw:0,4)"
	sudo systemctl start spkr-vi-feedback; sleep 5
	log "  pcm4c after 5 s: $(st 4c)"
	grep -q closed "/proc/asound/card0/pcm4c/sub0/status" && ok "V/I PCM stays closed while the speakers are off" || bad "V/I PCM open without playback"
	sudo systemctl stop spkr-vi-feedback
	journalctl -u spkr-vi-feedback -b --no-pager -n 30 > "$O/service.txt"; sed 's/^/  | /' "$O/service.txt" | tail -8 | tee -a "$O/summary.txt"
fi

if [ $S -ge 2 ]; then
	log "== card profile off/on (restart_playback path, no stream)"
	pc=alsa_card.platform-sound
	prof=$(pactl list cards | awk -v c=$pc '/^[[:space:]]*Name: /{n=($2==c)} n && /^[[:space:]]*Active Profile: /{sub(/^[[:space:]]*Active Profile: /,""); print; exit}')
	def=$(pactl get-default-sink)
	pactl set-card-profile $pc off; sleep 5
	log "  off: sinks=$(pactl list short sinks | awk '{print $2}' | tr '\n' ' ')"
	pactl set-card-profile $pc "$prof"; sleep 3
	log "  back: profile='$prof' sinks=$(pactl list short sinks | awk '{print $2}' | tr '\n' ' ') default=$(pactl get-default-sink)"
	[ "$(pactl get-default-sink)" = "$def" ] && ok "default sink restored ($def)" || bad "default sink was $def, now $(pactl get-default-sink)"
	pactl list short sinks | grep -q speaker_protect_in && ok "Speakers (protected) is back" || bad "Speakers (protected) missing after the profile toggle"
fi

if [ $S -ge 3 ]; then
	log "== silent speaker graph + V/I capture"
	cleanup() {
		pkill -x arecord; pkill -x aplay
		for c in 'WSA WSA_RX0 Digital Mute' 'WSA WSA_RX1 Digital Mute'; do amixer -c0 -q cset name="$c" 1 2>/dev/null || amixer -c0 -q cset name="$c" on; done
		ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _disdev Speaker >> "$O/ucm.txt" 2>&1
		systemctl --user start pipewire.socket pipewire-pulse.socket wireplumber pipewire 2>/dev/null
	}
	trap cleanup EXIT
	systemctl --user stop pipewire.socket pipewire-pulse.socket pipewire pipewire-pulse wireplumber 2>/dev/null; sleep 1
	ALSA_CONFIG_UCM2=$UCM alsaucm -c hw:0 set _verb HiFi set _enadev Speaker > "$O/ucm.txt" 2>&1
	for c in 'SpkrLeft DAC Switch' 'SpkrRight DAC Switch'; do amixer -c0 -q cset name="$c" off; done
	for c in 'SpkrLeft PA Volume' 'SpkrRight PA Volume' 'WSA WSA_RX0 Digital Volume' 'WSA WSA_RX1 Digital Volume'; do amixer -c0 -q cset name="$c" 0; done
	for c in 'WSA WSA_RX0 Digital Mute' 'WSA WSA_RX1 Digital Mute'; do amixer -c0 -q cset name="$c" 1 2>/dev/null || amixer -c0 -q cset name="$c" on; done
	for c in 'WSA WSA_AIF_VI Mixer WSA_SPKR_VI_1' 'WSA WSA_AIF_VI Mixer WSA_SPKR_VI_2' 'MultiMedia5 Mixer WSA_CODEC_DMA_TX_0'; do amixer -c0 -q cset name="$c" 1; done
	# FE -> BE route (not part of the UCM device sequence)
	amixer -c0 -q cset name='WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia2' 1
	log "  route: $(amixer -c0 cget name='WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia2' | sed -n 's/.*: values=//p')"
	amixer -c0 contents > "$O/mixer.txt" 2>&1
	v=""; for c in 'SpkrLeft DAC Switch' 'SpkrRight DAC Switch' 'WSA WSA_RX0 Digital Mute' 'WSA WSA_RX1 Digital Mute' 'WSA WSA_RX0 Digital Volume' 'WSA WSA_RX1 Digital Volume'; do v="$v$(amixer -c0 cget name="$c" | sed -n 's/.*: values=//p') "; done
	log "  DAC L/R, mute L/R, digvol L/R: $v"
	[ "$v" = "off off on on 0 0 " ] || { bad "silence settings not in place, not playing"; exit 1; }
	timeout -s KILL 12 aplay -D hw:0,1 -f S16_LE -r 48000 -c 2 -d 5 /dev/zero > "$O/aplay.txt" 2>&1 &
	ap=$!
	for i in $(seq 1 25); do grep -q '^state: RUNNING' /proc/asound/card0/pcm1p/sub0/status && break; sleep 0.1; done
	log "  pcm1p: $(st 1p)"
	log "  dapm: $(sudo sh -c "head -n1 '/sys/kernel/debug/asoc/$CARD/sdw:1:0:0217:0204:00:0/dapm/SpkrLeft SPKR'")"
	if grep -q '^state: RUNNING' /proc/asound/card0/pcm1p/sub0/status; then
		sleep 0.3
		timeout -s KILL 6 arecord -D hw:0,4 -f S32_LE -r 48000 -c 2 -d 2 -t raw "$O/vi.raw" > "$O/arecord.txt" 2>&1
		log "  arecord rc=$? bytes=$(stat -c %s "$O/vi.raw" 2>/dev/null) $(tr '\n' ' ' < "$O/arecord.txt" | cut -c1-160)"
		log "  first words: $(od -An -tx4 -N32 "$O/vi.raw" 2>/dev/null | tr -s ' ')"
		log "  non-0x80008000 words: $(od -An -v -tx4 "$O/vi.raw" | tr ' ' '\n' | grep -cvE '^(80008000|00000000|)$')"
	else
		bad "speaker PCM never RUNNING; V/I not opened"
	fi
	wait $ap; log "  aplay rc=$? $(tr '\n' ' ' < "$O/aplay.txt" | cut -c1-120)"
	for s in /sys/bus/soundwire/devices/sdw:1:0:0217:0204:00:*; do log "  amp ${s##*:}: $(cat "$s/status")"; done
	log "  adsp: $(cat /sys/class/remoteproc/remoteproc0/state)"
fi

sudo dmesg | awk -v m="$mark" 'f{print} index($0,m)==1{f=1}' > "$O/dmesg.txt"
grep -iE 'q6apm|audioreach|apm|gpr|remoteproc|fatal|tplg|topology|wsa884x|soundwire|sdw|clash|parity|port' "$O/dmesg.txt" | tail -30 | sed 's/^/  dmesg: /' | tee -a "$O/summary.txt"
log "== $FAILS failure(s); results in $O"
