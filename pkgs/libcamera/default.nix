# libcamera with a monochrome path in the software ISP
# (../../nixos/libcamera-mono.nix), so the HM1092 IR camera (10-bit mono,
# R10_CSI2P) is a normal processed camera for libcamera and PipeWire users.
#
# Why: the SoftISP only handled Bayer sensors. softisp-mono-10bit-packed.patch
# turns every pixel into grey RGB in the CPU debayer and the GPU (EGL) shader,
# with black level, gains, contrast and gamma applied as usual, and feeds the
# same value to R, G and B in the statistics so AGC works. It is a local patch
# of this repo, not submitted upstream.
#
# The system swaps this build in by store path (system.replaceDependencies),
# which needs the same name as pkgs.libcamera, so pname stays unchanged.
#
# On a libcamera update: the patch touches the software_isp sources and the
# bayer_1x_packed.frag shader. If it still applies, check that `cam -l` lists
# the IR camera and that it streams a grey image with working exposure.
{ lib, libcamera }:
let
  patchedFor = "0.7.2";
  guard = import ../version-guard.nix { inherit lib; } {
    name = "libcamera";
    package = libcamera;
    inherit patchedFor;
    check = "Check that softisp-mono-10bit-packed.patch still applies and that the IR camera streams a grey image with working exposure (cam, qcam or a browser).";
  };
in
guard (
  libcamera.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./softisp-mono-10bit-packed.patch ];
  })
)
