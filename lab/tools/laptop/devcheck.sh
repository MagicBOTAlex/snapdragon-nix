#!/usr/bin/env bash
# Silent device check after hibernate/sleep: devcheck.sh  (run as botsnap)
# Nothing is played: sound is only checked for presence.
export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus
irq() { awk '$NF=="msm"{print $2}' /proc/interrupts | head -1; }
a=$(irq); sleep 1; b=$(irq)
# Real interface refresh from the INTF5 frame counter (needs iomem=relaxed): ~120 on the
# 120 Hz panel; a stale pixel clock after a restore showed 240 with a black panel.
fps=; grep -q iomem=relaxed /proc/cmdline && fps=" intf_fps=$(sudo python3 ~/intffps.py 1 2>/dev/null | awk '{print $8}')"
echo "screen: dpu_irq/s=$((b-a)) crtc_active=$(sudo awk '/^crtc\[/{c=$0} /^\tactive=1/{print c}' /sys/kernel/debug/dri/1/state | wc -l) dpms=$(cat /sys/class/drm/card1-eDP-1/dpms) kwin=$(pgrep -c kwin_wayland)$fps"
echo "rproc: $(for r in /sys/class/remoteproc/remoteproc*; do echo -n "$(cat $r/name)=$(cat $r/state) "; done)"
# Wi-Fi
gw=$(ip -4 route show dev wlP4p1s0 default 2>/dev/null | awk '{print $3}' | head -1)
echo "wifi: $(nmcli -t -f DEVICE,STATE,CONNECTION dev | grep ^wlP4p1s0:) ip=$(ip -4 -br addr show wlP4p1s0 | awk '{print $3}') ping(${gw:-none})=$([ -n "$gw" ] && ping -c3 -W2 -I wlP4p1s0 $gw 2>/dev/null | grep -o '[0-9]*% packet loss')"
# BLE
echo "ble: ctrl=$(bluetoothctl list | grep -c Controller) devices_seen=$(timeout 14 bluetoothctl --timeout 10 scan le 2>/dev/null | grep -c NEW)"
# Sound: card and playback devices present (nothing is played)
card=$(awk '/X1E80100|Aspire/{print $1; exit}' /proc/asound/cards)
if [ -n "$card" ]; then
  echo "sound: card=$card playback_pcms=$(ls -d /proc/asound/card$card/pcm*p 2>/dev/null | wc -l) sinks=$(pactl list short sinks 2>/dev/null | grep -vc monitor)"
else echo "sound: no ASoC card"; fi
# Mic: record 3 s from the default source (recording only), RMS of the samples
if [ -n "$card" ]; then
  rm -f /tmp/mic.raw
  timeout 8 parecord --raw --format=s16le --rate=48000 --channels=1 /tmp/mic.raw >/dev/null 2>&1 & p=$!; sleep 3; kill $p 2>/dev/null; wait $p 2>/dev/null
  echo "mic: bytes=$(stat -c %s /tmp/mic.raw 2>/dev/null) rms=$(python3 -c "import array,math; a=array.array('h',open('/tmp/mic.raw','rb').read()); print(round(math.sqrt(sum(x*x for x in a)/max(len(a),1)),1) if a else 'n/a')" 2>/dev/null) source=$(pactl get-default-source 2>/dev/null)"
else echo "mic: no ASoC card"; fi
# NPU: CDSP + FastRPC (the npu-load service does a FastRPC query every second)
echo "npu: fastrpc_dev=$(ls /dev/fastrpc-cdsp* 2>/dev/null | wc -l) svc=$(systemctl is-active npu-load.service) load=$(head -c 60 /run/npu-load 2>/dev/null)"
echo "battery: $(cat /sys/class/power_supply/qcom-battmgr-bat/capacity 2>/dev/null)% $(cat /sys/class/power_supply/qcom-battmgr-bat/status 2>/dev/null)"
echo "failed: $(systemctl --failed --no-legend | awk '{print $2}' | tr '\n' ' ')"
