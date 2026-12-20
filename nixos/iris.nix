# Iris hardware encode through ffmpeg (h264_v4l2m2m / hevc_v4l2m2m).
#
# qcom-iris pads the encoder input height to 32 lines (1280x720 NV12 is
# reported as 1280x736). ffmpeg's V4L2 wrapper then copied
# linesize * padded_height from every plane and read past the end of the
# source frame, so 720p/1080p encodes crashed with SIGSEGV. The patch copies
# only the frame's rows (lab/notes/test-iris-encode.md).
#
# Only the ffmpeg CLI is replaced (hiPrio). Overlaying pkgs.ffmpeg would
# rebuild every package that links libavcodec; those keep the stock library.
{ pkgs, lib, ... }:
let
  ffmpegIris = pkgs.ffmpeg.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/ffmpeg/0001-avcodec-v4l2_buffers-copy-only-the-frame-rows-into-packed-buffers.patch
    ];
  });
in
{
  environment.systemPackages = [ (lib.hiPrio ffmpegIris) ];
}
