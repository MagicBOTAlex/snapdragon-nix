# IR camera (Himax HM1092) as a plain V4L2 device for face authentication and
# other V4L2/OpenCV users, with no CPU conversion:
#
#   ir-camera-setup            # route sensor -> CSIPHY0 -> CSID1 -> VFE1 RDI0
#   /dev/video-ir              # 560x360 V4L2_PIX_FMT_Y10 (16-bit, LSB aligned)
#
# The CSID unpacks the 10-bit MIPI data (patch 2563), and the video node adopts
# the routed size and format on S_FMT, so OpenCV's VideoCapture("/dev/video-ir")
# works as is. The IR LED (LM3644) is lit while the node streams.
#
# The route uses CSID1/VFE1 so the RGB webcam (libcamera, CSID0/VFE0) can run
# at the same time. libcamera disables the link again when it enumerates
# cameras (PipeWire does at login, `cam -l` does), so run ir-camera-setup right
# before opening the device; it is idempotent and takes ~20 ms.
{ pkgs, ... }:
let
  irCameraSetup = pkgs.writeShellApplication {
    name = "ir-camera-setup";
    runtimeInputs = [ pkgs.v4l-utils pkgs.gnugrep pkgs.coreutils ];
    text = ''
      M=/dev/media0
      W=560 H=360
      F="Y10_1X10/''${W}x''${H} field:none"
      FU="Y10_2X8_PADHI_LE/''${W}x''${H} field:none"
      media-ctl -d "$M" -l '"msm_csiphy0":1->"msm_csid1":0[1],"msm_csid1":1->"msm_vfe1_rdi0":0[1]'
      media-ctl -d "$M" -V "\"hm1092 4-0024\":0[fmt:$F],\"msm_csiphy0\":0[fmt:$F],\"msm_csid1\":0[fmt:$F],\"msm_csid1\":1[fmt:$FU],\"msm_vfe1_rdi0\":0[fmt:$FU]"
      v4l2-ctl -d /dev/video-ir --set-fmt-video="width=$W,height=$H,pixelformat=Y10 "
    '';
  };
in
{
  environment.systemPackages = [ irCameraSetup ];

  services.udev.extraRules = ''
    SUBSYSTEM=="video4linux", ATTR{name}=="msm_vfe1_video0", SYMLINK+="video-ir"
  '';
}
