#!/usr/bin/env bash
# Split a black screen into "GPU renders wrong" and "scanout shows nothing":
#   gfxtest.sh shot TAG     KWin screenshot (GPU-composited, read back) -> /tmp/shot-TAG.png
#   [OVERLAY=1] gfxtest.sh pattern SECS  CPU-drawn modetest pattern on eDP from VT 2 (no GPU),
#                           held for SECS seconds, then back to the previous VT   (sudo)
#   gfxtest.sh dpms SECS    output off for SECS (MDSS/DPU runtime-suspend), then on again;
#                           prints the MDSS/DPU runtime PM status while off
#   gfxtest.sh underrun     INTF5 underrun / vsync bits of the DPU top interrupt status
MODETEST=${MODETEST:-$(ls -d /nix/store/*-libdrm-*-bin/bin/modetest | head -1)}
session() { export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus; }
case "$1" in
  shot)
    session; timeout 20 spectacle -b -n -f -o /tmp/shot-$2.png >/dev/null 2>&1; ls -l /tmp/shot-$2.png ;;
  dpms)
    session; kscreen-doctor --dpms off >/dev/null 2>&1; sleep "${2:-15}"
    for d in ae00000.display-subsystem ae01000.display-controller aea0000.displayport-controller; do
      echo -n "$d=$(cat /sys/bus/platform/devices/$d/power/runtime_status) "; done; echo
    kscreen-doctor --dpms on >/dev/null 2>&1; echo "dpms on" ;;
  underrun)
    # DPU top INTR_STATUS (0xae01014): bit 22 = INTF5 underrun, bit 23 = INTF5 vsync
    s=$(sudo python3 -c "import mmap,os; f=os.open('/dev/mem',os.O_RDONLY|os.O_SYNC); m=mmap.mmap(f,4096,mmap.MAP_SHARED,mmap.PROT_READ,offset=0xae01000); print(hex(memoryview(m).cast('I')[0x14//4]))")
    echo "top INTR_STATUS=$s underrun=$(( (s >> 22) & 1 )) vsync=$(( (s >> 23) & 1 ))" ;;
  pattern)
    vt=$(fgconsole); chvt 2; sleep 2
    c=$($MODETEST -M msm -c | awk '/eDP-1/{print $1; exit}')
    # modetest keeps the pattern up until a key is read from stdin
    # OVERLAY=1 adds an 800x600 NV12 plane: YUV forces a VIG pipe next to the DMA one
    ov=; [ -n "${OVERLAY:-}" ] && ov="-P 75@114:800x600+400+300@NV12"
    sleep "${2:-15}" | $MODETEST -M msm -s "$c:1920x1200-120" $ov >/tmp/modetest.log 2>&1
    echo "modetest connector $c: $(head -c 300 /tmp/modetest.log | tr '\n' ' ')"
    chvt "$vt" ;;
  *) sed -n '2,5p' "$0"; exit 1 ;;
esac
