# libcamera with a monochrome path in the software ISP, so the HM1092 IR camera
# (10-bit mono, R10_CSI2P) is offered as a normal processed camera to libcamera
# and PipeWire users (browsers, cam, qcam), not only as raw frames.
#
# softisp-mono-10bit-packed.patch: the CPU debayer and the GPU (EGL) shader turn
# every pixel into grey RGB, with black level, gains, contrast and gamma applied
# as usual; the statistics feed the same value to R, G and B so AGC works.
#
# Almost the whole desktop links libcamera through PipeWire, so instead of
# rebuilding it all the patched library is swapped into the closure by store
# path (system.replaceDependencies). The derivation keeps the same name, which
# that requires. The patched package is ../pkgs/libcamera (also the flake's
# packages.libcamera-mono).
{ lib, pkgs, ... }:
let
  libcameraMono = import ../pkgs/libcamera { inherit lib; inherit (pkgs) libcamera; };
in
{
  system.replaceDependencies.replacements = [
    {
      oldDependency = pkgs.libcamera;
      newDependency = libcameraMono;
    }
  ];

  # Both cameras are "Built-in Front Camera" by default; name the IR one.
  services.pipewire.wireplumber.extraConfig."51-ir-camera-name" = {
    "monitor.libcamera.rules" = [
      {
        matches = [ { "node.name" = "~libcamera_input.*cci_ac15000.*camera_24"; } ];
        actions.update-props = {
          "node.description" = "Built-in IR Camera";
          "node.nick" = "IR Camera";
        };
      }
    ];
  };
}
