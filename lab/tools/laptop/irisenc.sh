#!/usr/bin/env bash
# irisenc.sh [FFMPEG]  - Iris H.264/HEVC encode check with exact-size raw NV12 input.
# For each size: rawvideo NV12 (SMPTE bars, 30 frames) -> h264_v4l2m2m / hevc_v4l2m2m,
# then exit code, decoded frame count/size, and PSNR against the source.
# The raw input is what crashed the unpatched ffmpeg at 720p/1080p (SIGSEGV).
FF=${1:-ffmpeg}; FP=${FF%ffmpeg}ffprobe; T=$(mktemp -d)
printf '%-10s %-6s %-4s %-18s %s\n' size codec rc frames psnr_avg
for s in 640x480 1280x720 1920x1080 1366x768; do
  $FF -v error -y -f lavfi -i smptehdbars=size=$s:rate=30 -frames:v 30 -pix_fmt nv12 -f rawvideo $T/in.nv12
  for c in h264 hevc; do
    $FF -hide_banner -v error -y -f rawvideo -pix_fmt nv12 -s $s -r 30 -i $T/in.nv12 \
      -c:v ${c}_v4l2m2m -b:v 8M $T/out-$c.mp4 2>$T/err; rc=$?
    fr=$($FP -v error -count_frames -select_streams v:0 -show_entries stream=width,height,nb_read_frames -of csv=p=0 $T/out-$c.mp4 2>/dev/null)
    ps=$($FF -hide_banner -i $T/out-$c.mp4 -f rawvideo -pix_fmt nv12 -s $s -r 30 -i $T/in.nv12 \
      -lavfi "[0:v]setpts=N[a];[1:v]setpts=N[b];[a][b]psnr" -f null - 2>&1 | grep -o 'average:[0-9.inf]*')
    printf '%-10s %-6s %-4s %-18s %s\n' $s $c $rc "${fr:-none}" "${ps:-n/a}"
  done
done
rm -rf $T
