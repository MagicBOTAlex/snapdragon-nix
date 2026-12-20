#!/usr/bin/env bash
# Grab raw frames from the HM1092 IR sensor (CCI0 0x24 -> CSIPHY0 -> CSID0 -> VFE0 RDI0).
#   irshot.sh TAG [N]   -> /tmp/irshot-TAG.pgm (8-bit, last of N frames; default 8)
#   PICK=max irshot.sh ...  keeps the brightest frame instead (for flash strobes)
# Y10 is captured packed (MIPI RAW10, Y10P); converted to 8-bit by dropping the 2 LSBs.
set -e
B=$(ls -d /nix/store/*-v4l-utils-*/bin | head -1); M=/dev/media0
W=560; H=360; N=${2:-8}
F="Y10_1X10/${W}x${H} field:none"
$B/media-ctl -d $M -r
$B/media-ctl -d $M -l '"msm_csiphy0":1->"msm_csid0":0[1],"msm_csid0":1->"msm_vfe0_rdi0":0[1]'
$B/media-ctl -d $M -V "\"hm1092 4-0024\":0[fmt:$F],\"msm_csiphy0\":0[fmt:$F],\"msm_csid0\":0[fmt:$F],\"msm_csid0\":1[fmt:$F],\"msm_vfe0_rdi0\":0[fmt:$F]"
V=/dev/$(basename $(dirname $(grep -l '^msm_vfe0_video0$' /sys/class/video4linux/*/name)))
rm -f /tmp/irshot-$1.raw
timeout 20 $B/v4l2-ctl -d $V --set-fmt-video=width=$W,height=$H,pixelformat=Y10P \
  --stream-mmap --stream-count=$N --stream-to=/tmp/irshot-$1.raw 2>&1 | tail -c 200 | tr -d '<\n'
python3 -I - /tmp/irshot-$1.raw /tmp/irshot-$1.pgm $W $H ${PICK:-last} <<'PY'
import sys
src, dst, w, h = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
stride = (w * 5 // 4 + 63) // 64 * 64              # bytesperline (704 for 560)
d = open(src, "rb").read(); fs = stride*h
frames = [d[i:i+fs] for i in range(0, len(d) - fs + 1, fs)]
d = max(frames, key=sum) if sys.argv[5] == "max" else frames[-1]
print("frame sums:", " ".join(str(sum(f)//fs) for f in frames))
px = bytearray()
for y in range(h):
    row = d[y*stride:(y+1)*stride]
    for i in range(0, w*5//4, 5): px += row[i:i+4]     # 4 MSB bytes per 5-byte group
px = px[:w*h]
open(dst, "wb").write(b"P5 %d %d 255\n" % (w, h) + px)
print(f"{dst} stride={stride} mean={sum(px)/len(px):.1f} max={max(px)}")
PY
