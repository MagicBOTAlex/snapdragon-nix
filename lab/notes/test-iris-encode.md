# Iris hardware encode above 480p (2026-12-05, gen 90)

## Symptom
`h264_v4l2m2m` / `hevc_v4l2m2m` returned rc=0 at 640x480 but crashed with SIGSEGV
(rc=139) at 1280x720 and 1920x1080 when fed exact-size frames (`-f rawvideo -pix_fmt nv12`).
Frames from lavfi sometimes survived, sometimes crashed at 720p.

## Root cause (userspace, not the kernel)
- qcom-iris pads the encoder input height to 32 lines: `S_FMT` 1280x720 NV12 on the
  OUTPUT queue returns **1280x736**, 1 plane, bytesperline 1280, sizeimage 1413120. That is
  allowed by V4L2.
- ffmpeg `libavcodec/v4l2_buffers.c:v4l2_buffer_swframe_to_buf()` copies
  `linesize * driver_height` bytes for every plane of a single-buffer format. With 736/368
  rows against a 720/360-row frame it reads past the end of the source.
- A rawvideo frame is exactly w*h*3/2 bytes, so the copy walks off the mapping
  (coredump: `__memcpy` <- `ff_v4l2_buffer_avframe_to_buf`). Pool-allocated frames have
  padding, so the same over-read only sometimes faults. 480 is already 32-aligned.
- The kernel encode itself is fine: lavfi encodes that did not crash measured 58-65 dB
  PSNR on static SMPTE bars.

## Fix
`patches/ffmpeg/0001-avcodec-v4l2_buffers-copy-only-the-frame-rows-into-packed-buffers.patch`:
copy each plane row by row (source linesize, driver bytesperline), only the frame's rows,
and place each plane at the driver's padded offset. `nixos/iris.nix` installs that ffmpeg
with `hiPrio`; `pkgs.ffmpeg` is not overlaid, so nothing that links libavcodec is rebuilt
(they keep the stock library and the bug if they encode through V4L2).

## Verification (gen 90, `lab/tools/laptop/irisenc.sh`, raw NV12 input, 30 frames)

| size | h264 | hevc |
|---|---|---|
| 640x480 | rc 0, 30 frames, 65.4 dB | rc 0, 67.4 dB |
| 1280x720 | rc 0, 62.5 dB | rc 0, 67.2 dB |
| 1920x1080 | rc 0, 58.6 dB | rc 0, 70.1 dB |
| 1366x768 | rc 0, 65.3 dB | rc 0, 70.0 dB |

1366x768 also covers linesize != bytesperline. Encode and decode still work after an
s2idle cycle.

## Separate limitation: MKV output deadlocks
`... -c:v h264_v4l2m2m out.mkv` fails with "Could not write header (incorrect codec
parameters ?)" and ffmpeg then deadlocks in teardown (threads in futex wait, ignores
SIGTERM; needs SIGKILL). The V4L2 encoder has no SPS/PPS extradata at header time, which
Matroska needs. MP4 (index written at the end) and raw `.h264`/`.hevc` work. Not fixed.
