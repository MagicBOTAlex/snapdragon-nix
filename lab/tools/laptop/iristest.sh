#!/usr/bin/env bash
# Iris hardware video decode check: iristest.sh
# Decodes a generated H.264 clip with the V4L2 decoder (h264_v4l2m2m -> qcom-iris) and
# compares the frame md5 with the software decoder. Prints MATCH / DIFFER / the error.
f=/tmp/iris-h264.mp4
[ -s $f ] || ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=1920x1080:rate=30 -t 3 \
  -pix_fmt yuv420p -c:v libx264 -preset veryfast $f
sw=$(ffmpeg -loglevel error -i $f -pix_fmt nv12 -f md5 - 2>&1 | tail -1)
hw=$(timeout 60 ffmpeg -loglevel error -c:v h264_v4l2m2m -i $f -pix_fmt nv12 -f md5 - 2>&1 | tail -1)
echo "iris: sw=$sw hw=${hw:-<no output>} $([ -n "$hw" ] && [ "$sw" = "$hw" ] && echo MATCH || echo DIFFER)"
