#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# spkr-vi-feedback: keep the WSA884x speaker V/I feedback capture running while the speakers
# play (DSP speaker protection: AudioReach SP 0x070010E2 + SP_VI 0x070010E3).
#
# Origin: userspace/spkr-vi-feedback.sh of x1e-speakers by Kirill Mitrofanov
# <kmitrqq@gmail.com>, https://github.com/justririll/x1e-speakers, commit 83c4f1f
# ("spkr-vi-feedback: reset the bus via the card profile", 2026-10-23), GPL-2.0-only.
# Written for the Asus Vivobook S15 (S5507QA); its commits carry a
# "Co-Authored-By: Claude" trailer. All credit for the design and the findings it encodes
# (VI must start after the playback graph runs, the 0x80008000 no-data pattern, the
# card-profile bus reset) goes to the upstream author.
#
# Changes for the Acer Aspire 14 AI (snapdragon-nix), marked "[acer]":
#  - CARD_ID default X1E80100ACERAsp. PCM numbers are upstream's: speaker hw:N,1
#    (MultiMedia2, our UCM's Speaker PlaybackPCM), V/I hw:N,4 (MultiMedia5 in the SP topology).
#  - WARMUP / RESTART_PLAYBACK / AMP_REGS switches (default 1 = upstream behaviour), so the
#    first tests can run without the boot-time warm-up stream or the profile toggle.
#  - mute(): fallback volume 81 (our kernel cap for WSA RX digital volume; upstream's 84 is
#    out of range here).
#  - restart_playback(): the active profile is read from the platform-sound card's own
#    entry, not from the first card pactl lists.
#  - ensure_speaker_node(): after the warm-up, restart WirePlumber if the warm-up's PCM
#    use made it miss the speaker sink at session start.
#  - restart_playback(): verified/retried profile restore, never restore "off";
#    vi_failed() backs off between hopeless capture restarts; startup stays inert
#    (one loud ERROR) instead of muting/toggling when the wsa-vi DT overlay is
#    missing from the booted DTB.
#  - idle: block on PipeWire events (`pactl subscribe`, IDLE_TIMEOUT fallback) instead of
#    polling every POLL seconds; POLL only applies while the speakers are on. Sleeps are
#    `read -t` on a FIFO, not forked `sleep`s.
#
# Keep the WSA speaker V/I feedback capture running while the speakers play.
#
# Speaker protection RX (WSA playback graph) only gets the measured coil state while the
# protection VI graph runs, i.e. while something captures MultiMedia5 (WSA_CODEC_DMA_TX_0).
# The VI graph links to the RX module of the playback graph that is open when it starts,
# so it is (re)started after the speakers power up and after every playback stream restart,
# and stopped when the speakers power down. Starting VI before playback hangs the APM.
# The V/I data is checked every second; without it the capture is restarted and, if that does
# not help, the speakers are muted until feedback works again (see mute) and the playback is
# restarted (see restart_playback).
set -u

CARD_ID=${CARD_ID:-X1E80100ACERAsp}	# [acer]
PCM_DEV=${PCM_DEV:-4}
SPK_PCM=${SPK_PCM:-1}	# speaker playback PCM (UCM: hw:N,1)
POLL=${POLL:-0.2}
SPK_NODE=${SPK_NODE:-alsa_output.platform-sound.HiFi__Speaker__sink}	# [acer]
IDLE_TIMEOUT=${IDLE_TIMEOUT:-5}		# [acer] idle: wait for a PipeWire event, at most this long
WARMUP=${WARMUP:-1}			# [acer] 0: no boot-time silent warm-up stream
RESTART_PLAYBACK=${RESTART_PLAYBACK:-1}	# [acer] 0: never toggle the PipeWire card profile
AMP_REGS=${AMP_REGS:-1}			# [acer] 0: no SoundWire debugfs register dump
VOL_DEFAULT=${VOL_DEFAULT:-81}		# [acer] WSA RX digital volume cap (0 dB would be 84)

card=""
for c in /proc/asound/card[0-9]*; do
	[ "$(cat "$c/id" 2>/dev/null)" = "$CARD_ID" ] && card=${c##*card}
done
[ -n "$card" ] || { echo "card $CARD_ID not found"; exit 1; }

dapm=$(ls -d /sys/kernel/debug/asoc/*/sdw:*:0217:0204:00:0/dapm 2>/dev/null | head -n 1)
[ -n "$dapm" ] || { echo "wsa884x DAPM debugfs not found"; exit 1; }
spkr="$dapm/SpkrLeft SPKR"

ctl() { amixer -q -D "hw:$card" cset name="$1" "$2" || echo "failed to set $1"; }

setup_mixers() {
	ctl "WSA WSA_AIF_VI Mixer WSA_SPKR_VI_1" 1
	ctl "WSA WSA_AIF_VI Mixer WSA_SPKR_VI_2" 1
	ctl "MultiMedia5 Mixer WSA_CODEC_DMA_TX_0" 1
}

spkr_on() { case "$(head -n 1 "$spkr" 2>/dev/null)" in *": On"*) return 0 ;; esac; return 1; }

# Changes whenever a playback stream is (re)started
playback_key() {
	for s in /proc/asound/card"$card"/pcm*p/sub0/status; do
		grep -E "^(state|trigger_time|owner_pid)" "$s" 2>/dev/null
	done | tr -d '\n'
}

pid=""
rpid=""
key=""
last_prof=""	# [acer] last live card profile (see restart_playback)
probe=/run/spkr-vi-probe.raw
fifo=/run/spkr-vi.fifo
state=/var/lib/spkr-vi-feedback
retries=0
tick=0

# V/I data in the latest probe? Samples are 0x80008000 (or 0) when the amplifiers send nothing;
# with real feedback they never are, even on digital silence (pilot tone, noise).
vi_ok() {
	[ -s "$probe" ] || return 1
	[ $(( $(date +%s) - $(stat -c %Y "$probe") )) -le 3 ] || return 1	# capture stalled
	[ -n "$({ od -An -v -tx4 "$probe" | tr ' ' '\n'; } 2>/dev/null | grep -m 1 -vE '^(80008000|00000000|)$')" ]
}

# Fail-safe: without feedback the protection cannot see the coil temperature and excursion, so
# mute the speakers (WSA digital volume, not used by UCM / PipeWire) until V/I data comes back.
VOLS="WSA WSA_RX0 Digital Volume|WSA WSA_RX1 Digital Volume"
mute() {
	[ -e "$state/volume" ] && return
	mkdir -p "$state"
	amixer -D "hw:$card" cget name="WSA WSA_RX0 Digital Volume" | sed -n 's/.*: values=\([0-9]*\).*/\1/p' > "$state/volume.new"
	[ -s "$state/volume.new" ] || echo "$VOL_DEFAULT" > "$state/volume.new"	# [acer] was 84 (0 dB)
	mv "$state/volume.new" "$state/volume"
	echo "$VOLS" | tr '|' '\n' | while read -r v; do ctl "$v" 0; done
	echo "ERROR: no V/I feedback, speakers muted until it works again"
}

unmute() {
	[ -e "$state/volume" ] || return
	vol=$(cat "$state/volume")
	echo "$VOLS" | tr '|' '\n' | while read -r v; do ctl "$v" "$vol"; done
	rm -f "$state/volume"
	echo "V/I feedback works, speakers unmuted (digital volume $vol)"
}

# Speaker playback PCM running (not only prepared: DAPM powers the speakers up at prepare)
spkr_running() { grep -q "^state: RUNNING" "/proc/asound/card$card/pcm${SPK_PCM}p/sub0/status" 2>/dev/null; }

start_vi() {
	# VI started before the playback graph runs gets no data for the whole stream, also after
	# restarts (PipeWire prepares the PCM a while before it starts it).
	for i in 1 2 3 4 5 6 7 8 9 10; do spkr_running && break; sleep 0.2; done
	spkr_running || return
	sleep 0.3	# let the playback graph start first
	spkr_on || return
	setup_mixers
	rm -f "$probe" "$fifo"
	mkfifo "$fifo"
	# A 50 ms probe of the V/I data every second for vi_ok. arecord writes to a FIFO (not a
	# pipe) so that stop_vi can kill arecord itself: when the speakers power down it blocks in
	# read and a shell pipeline job would never finish.
	{ while head -c 19200 > "$probe.new" && [ -s "$probe.new" ]; do
		mv -f "$probe.new" "$probe"
		head -c 364800 > /dev/null
	done; } < "$fifo" &
	rpid=$!
	arecord -q -D "hw:$card,$PCM_DEV" -c 2 -r 48000 -f S32_LE -t raw > "$fifo" &
	pid=$!
	key=$(playback_key)
	tick=0
	echo "V/I feedback started (pid $pid)"
}

# Diagnostics: read-only dump of the amplifiers' PA FSM state / error conditions (0x3430..0x3439),
# FSM bypass (0x343d), IV sense enable / status (0x3026, 0x3034) and interrupt status (0x3583..4)
amp_regs() {
	[ "$AMP_REGS" = 1 ] || return 0	# [acer]
	for d in /sys/kernel/debug/soundwire/master-*/sdw:*:0217:0204:00:*; do
		[ -e "$d/read_buffer" ] || continue
		out=""
		for r in 0x3430:10 0x343d:1 0x3026:1 0x3034:1 0x3583:2; do
			echo 0 > "$d/command_type"; echo $((${r%:*})) > "$d/start_address"
			echo 1 > "$d/command"; echo "${r#*:}" > "$d/num_bytes"; echo 1 > "$d/go"
			out="$out ${r%:*}:$(sed -n 's/.*val \(0x[0-9a-f]*\).*/\1/p' "$d/read_buffer" | tr '\n' ' ')"
		done
		echo "amp ${d##*:}: $(cat "/sys/bus/soundwire/devices/${d##*/}/status" 2>/dev/null)$out"
	done 2>/dev/null
}

# Some playback starts leave the amplifiers without V/I for the whole stream, sometimes
# because they dropped off the SoundWire bus (status UNATTACHED, register reads fail).
# Restarting the capture does not help; letting the bus runtime suspend (clock stop) and
# resume does, it enumerates the amplifiers again. PipeWire ignores sink suspends while
# streams play, so switch the card profile off for 5 s (> 3 s SoundWire autosuspend) and
# back, as the user owning the playback PCM.
restart_playback() {
	[ "$RESTART_PLAYBACK" = 1 ] || { echo "playback restart disabled (RESTART_PLAYBACK=0)"; return; }	# [acer]
	owner=$(sed -n 's/^owner_pid *: //p' "/proc/asound/card$card/pcm${SPK_PCM}p/sub0/status" 2>/dev/null)
	[ -n "$owner" ] || return
	uid=$(stat -c %u "/proc/$owner") || return
	user=$(stat -c %U "/proc/$owner") || return
	pa() { runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$uid" pactl "$@"; }
	pcard=$(pa list cards short | sed -n 's/^[0-9]*\t\(alsa_card\.platform-sound\)\t.*/\1/p' | head -n 1)
	# [acer] profile of this card, not of the first card listed
	prof=$(pa list cards | awk -v c="$pcard" '/^[[:space:]]*Name: /{n=($2==c)} n && /^[[:space:]]*Active Profile: /{sub(/^[[:space:]]*Active Profile: /,""); print; exit}')
	# [acer] Never "restore" to off: if an earlier restart died mid-toggle the
	# active profile is off and there is nothing to restart from; fall back to
	# the last profile that was actually live.
	if [ -n "$prof" ] && [ "$prof" != off ]; then last_prof="$prof"; fi
	prof=${last_prof:-$prof}
	[ -n "$pcard" ] && [ -n "$prof" ] && [ "$prof" != off ] || { echo "no PipeWire card to restart"; return; }
	echo "restarting speaker playback (card profile off for 5 s as $user)"
	pa set-card-profile "$pcard" off && sleep 5
	# [acer] Verify the restore: pactl can fail with "Protocol error" while
	# WirePlumber is still reconfiguring after the toggle; retry instead of
	# leaving the card profiled off (no sinks) until someone notices.
	cur=""
	for i in 1 2 3 4 5 6; do
		pa set-card-profile "$pcard" "$prof" 2>/dev/null || true
		cur=$(pa list cards | awk -v c="$pcard" '/^[[:space:]]*Name: /{n=($2==c)} n && /^[[:space:]]*Active Profile: /{sub(/^[[:space:]]*Active Profile: /,""); print; exit}')
		[ "$cur" = "$prof" ] && break
		echo "playback restart: restore attempt $i left profile '$cur', retrying"
		sleep 3
	done
	[ "$cur" = "$prof" ] || echo "ERROR: speaker playback restart failed, card profile is '$cur'"
}

# No V/I data: restart the capture once, then mute and restart the playback, keep retrying
vi_failed() {
	[ "$retries" -eq 0 ] && amp_regs
	retries=$((retries + 1))
	[ "$retries" -gt 1 ] && mute
	if [ "$retries" -eq 2 ] || [ $((retries % 10)) -eq 0 ]; then
		stop_vi
		restart_playback
	elif [ "$retries" -eq 1 ] || [ $((retries % 5)) -eq 0 ]; then
		stop_vi
		start_vi
	fi
	# [acer] Back off between hopeless restarts: arecord exits at once on EINVAL
	# and a tight loop hammers the SoundWire bus (bus clashes, parity errors)
	# far worse than the failure it is trying to fix. fd 4 is the idle FIFO.
	delay=$retries; [ $delay -gt 10 ] && delay=10
	read -r -t "$delay" _ <&4 || true
}

# Called every second while V/I runs
check_vi() {
	if vi_ok; then
		retries=0
		unmute
	else
		echo "WARNING: V/I feedback has no data"
		vi_failed
	fi
}

# The first speaker stream after boot does not get V/I data from the amplifiers (later
# ones do): run a short silent stream with V/I capture once, before anything else plays.
warm_up() {
	[ "$WARMUP" = 1 ] || { echo "warm-up disabled (WARMUP=0)"; return; }	# [acer]
	[ -e /run/spkr-vi-warm ] && return
	spkr_on && return
	ctl "WSA WSA RX0 MUX" AIF1_PB; ctl "WSA WSA RX1 MUX" AIF1_PB
	ctl "WSA WSA_RX0 INP0" RX0; ctl "WSA WSA_RX1 INP0" RX1
	ctl "WSA_CODEC_DMA_RX_0 Audio Mixer MultiMedia2" 1
	setup_mixers
	head -c 192000 /dev/zero > /run/spkr-vi-silence.raw
	aplay -q -D "hw:$card,1" -c 2 -r 48000 -f S16_LE -t raw /run/spkr-vi-silence.raw &
	ap=$!
	sleep 0.3
	arecord -q -D "hw:$card,$PCM_DEV" -c 2 -r 48000 -f S32_LE -d 1 -t raw /dev/null
	if wait $ap; then
		touch /run/spkr-vi-warm
		echo "warm-up done"
	else
		echo "warm-up skipped (speaker PCM busy)"
	fi
	rm -f /run/spkr-vi-silence.raw
}

# [acer] The warm-up holds the speaker PCM for a moment; when the PipeWire session starts
# at the same time, WirePlumber fails to open the speaker ("Device or resource busy"),
# gives up on HiFi__Speaker__sink and the speakers stay silent until it restarts. After
# the warm-up, give each running session up to 10 s to have the node, else restart its
# WirePlumber once.
ensure_speaker_node() {
	for sock in /run/user/*/pulse/native; do
		[ -S "$sock" ] || continue
		uid=${sock#/run/user/}; uid=${uid%%/*}
		user=$(id -nu "$uid" 2>/dev/null) || continue
		ux() { runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$uid" "$@"; }
		for i in 1 2 3 4 5 6 7 8 9 10; do
			ux pw-cli info "$SPK_NODE" >/dev/null 2>&1 && continue 2
			sleep 1
		done
		echo "speaker node missing for $user after the warm-up, restarting WirePlumber"
		ux systemctl --user restart wireplumber.service
	done
}

stop_vi() {
	[ -n "$pid" ] || return
	kill "$pid" 2>/dev/null
	kill -CONT "$pid" 2>/dev/null	# a stopped process only ends on SIGTERM once continued
	for i in 1 2 3 4 5; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
	kill -KILL "$pid" 2>/dev/null	# does not end on SIGTERM: do not hang here
	wait "$pid" 2>/dev/null
	wait "$rpid" 2>/dev/null
	echo "V/I feedback stopped"
	pid=""
	rpid=""
}

# [acer] Idle wait. While the speakers are off there is nothing to do until something
# starts playing, so instead of polling every POLL seconds (two forks each, ~40 wakeups/s
# on an idle laptop) block on PipeWire's event stream (`pactl subscribe` as the session
# user): a sink going to RUNNING wakes the loop at once. IDLE_TIMEOUT bounds the wait for
# playback that bypasses PipeWire, and is the plain wait when no session is running.
# `read -t` waits without forking a `sleep`.
idle_fifo=/run/spkr-vi-idle.fifo	# nobody writes it: `read -t` on it is a fork-free sleep
events_fifo=/run/spkr-vi-events.fifo
rm -f "$idle_fifo" "$events_fifo"
mkfifo -m 600 "$idle_fifo" "$events_fifo"
exec 4<> "$idle_fifo"
exec 3<> "$events_fifo"
events_pid=""
idle_wait() {
	if [ -z "$events_pid" ] || ! kill -0 "$events_pid" 2>/dev/null; then
		events_pid=""
		for sock in /run/user/*/pulse/native; do
			[ -S "$sock" ] || continue
			uid=${sock#/run/user/}; uid=${uid%%/*}
			user=$(id -nu "$uid" 2>/dev/null) || continue
			runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$uid" \
				pactl subscribe > "$events_fifo" 2>/dev/null &
			events_pid=$!
			break
		done
	fi
	# Events arrive on fd 3 while pactl runs; without it fd 3 stays empty and
	# the read is just the timeout.
	read -r -t "$IDLE_TIMEOUT" _ <&3 || true
}

trap 'stop_vi; [ -n "$events_pid" ] && kill "$events_pid" 2>/dev/null; exit 0' INT TERM

# [acer] Without the wsa-vi DT overlay (speaker-vi.nix) the WSA VI Capture DAI
# link does not exist: hw:0,4 opens always EINVAL, and the mute + card-profile
# toggle recovery would pop the speakers and make KDE re-detect the card on
# every playback start, forever (Dec 2026: the EL2 specialisation's DTB rename
# silently unmatched the overlay filter). Detect that once, log loudly, and
# stay inert: the kernel gain caps and the limiter still apply, only the live
# V/I protection is missing.
if [ ! -e /proc/device-tree/sound/wsa-vi-dai-link ]; then
	echo "ERROR: /proc/device-tree/sound/wsa-vi-dai-link missing: the acer-a14-wsa-vi DT overlay is not applied to the booted DTB; speakers run without V/I feedback protection"
	while :; do idle_wait; done
fi

setup_mixers
warm_up
ensure_speaker_node	# [acer]
while :; do
	if spkr_on; then
		if [ -z "$pid" ]; then
			start_vi
		elif [ "$(playback_key)" != "$key" ]; then
			stop_vi
			start_vi
		elif ! kill -0 "$pid" 2>/dev/null; then
			echo "WARNING: V/I capture exited"
			stop_vi
			vi_failed
		else
			tick=$((tick + 1))
			[ $((tick % 5)) -eq 0 ] && check_vi
		fi
	else
		[ -n "$pid" ] && stop_vi
		idle_wait	# [acer] was: sleep "$POLL" in every state
		continue
	fi
	read -r -t "$POLL" _ <&4 || true	# [acer] fork-free sleep "$POLL"
done
