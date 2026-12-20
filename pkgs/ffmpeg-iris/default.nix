# ffmpeg with the V4L2 m2m encoder-input copy fixed for Iris
# (../../nixos/iris.nix, lab/notes/test-iris-encode.md).
#
# Why: qcom-iris pads the encoder input height to 32 lines (1280x720 NV12 is
# reported as 1280x736). ffmpeg's V4L2 wrapper copied linesize * padded_height
# from every plane and read past the end of the source frame, so
# h264_v4l2m2m/hevc_v4l2m2m crashed with SIGSEGV at 720p and 1080p. The patch
# copies only the frame's rows. It is a local patch of this repo, not
# submitted upstream.
#
# On an ffmpeg update: if libavcodec/v4l2_buffers.c changed, check whether
# upstream now handles a padded driver height itself (then drop the patch),
# otherwise rebase it. Test with a 1280x720 and 1920x1080 h264_v4l2m2m encode.
{ lib, ffmpeg }:
let
  patchedFor = "9.0.1";
  guard = import ../version-guard.nix { inherit lib; } {
    name = "ffmpeg-iris";
    package = ffmpeg;
    inherit patchedFor;
    check = "Check that patches/ffmpeg/0001 still applies and that a 720p and a 1080p h264_v4l2m2m encode runs without SIGSEGV, or drop the patch if upstream fixed the padded-height copy.";
  };
in
guard (
  ffmpeg.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../../patches/ffmpeg/0001-avcodec-v4l2_buffers-copy-only-the-frame-rows-into-packed-buffers.patch
    ];
  })
)
