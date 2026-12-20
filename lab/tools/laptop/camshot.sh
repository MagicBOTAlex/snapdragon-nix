#!/usr/bin/env bash
# Take a picture with the laptop's own webcam (OV05C10 via libcamera SoftISP):
#   camshot.sh TAG   -> /tmp/camshot-TAG.ppm (last of 12 frames, so AE/AWB have settled)
rm -f /tmp/camshot-$1-*.ppm
# pick the OV05C10 by its DT path: the HM1092 IR sensor is also a libcamera camera now
c=$(cam -l 2>/dev/null | awk -F: '/camera@10/{print $1; exit}')
timeout 40 cam -c ${c:-1} --capture=12 --stream pixelformat=BGR888 --file="/tmp/camshot-$1-#.ppm" >/tmp/camshot-$1.log 2>&1
rc=$?
last=$(ls /tmp/camshot-$1-*.ppm 2>/dev/null | sort | tail -1)
if [ -n "$last" ]; then mv "$last" /tmp/camshot-$1.ppm; rm -f /tmp/camshot-$1-*.ppm; fi
echo "cam rc=$rc frames=$(grep -c "seq:" /tmp/camshot-$1.log) file=$(ls /tmp/camshot-$1.ppm 2>/dev/null)"
