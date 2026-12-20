# Both cameras as plain V4L2 devices for any V4L2 application (Firefox's
# default camera backend, Chromium, OBS, Zoom, ...): v4l2loopback devices
# "Webcam" and "IR Camera" in YUY2, fed by v4l2-relayd from libcamera.
#
# v4l2-relayd starts its libcamera pipeline only while a consumer has the
# loopback device open, so an unused camera costs nothing. The images come
# from libcamera's SoftISP (GPU), which also does exposure; the IR camera uses
# the mono SoftISP path from libcamera-mono.nix and lights its LED while it
# streams. Only the final conversion to YUY2 runs on the CPU, while in use.
#
# PipeWire applications keep using the libcamera nodes directly; the loopback
# devices are hidden from WirePlumber's V4L2 monitor so cameras are not listed
# twice.
{ lib, pkgs, ... }:
let
  # libcamera camera ids (DT paths)
  webcamId = "/base/soc@0/cci@ac16000/i2c-bus@1/camera@10";
  irId = "/base/soc@0/cci@ac15000/i2c-bus@0/camera@24";

  relay = { label, camera, width, height, framerate }: {
    enable = true;
    cardLabel = label;
    # The input pipeline must end in an element (v4l2-relayd links it to an
    # appsink), hence capsfilter rather than a bare caps string.
    # libcamerasrc (replaced by the mono-patched build, libcamera-mono.nix)
    extraPackages = [ pkgs.libcamera ];
    input = {
      pipeline = "libcamerasrc camera-name=${camera} ! video/x-raw,width=${toString width},height=${toString height} ! videoconvert ! capsfilter caps=video/x-raw,format=YUY2";
      format = "YUY2";
      inherit width height framerate;
    };
    output.format = "YUY2";
  };
in
{
  # nixpkgs lists v4l2-relayd for x86_64 only (it comes from Intel's IPU6
  # stack); it is plain C + GStreamer and builds on aarch64. ../pkgs/v4l2-relayd
  # (also the flake's packages.v4l2-relayd) allows aarch64.
  nixpkgs.overlays = [
    (final: prev: {
      v4l2-relayd = import ../pkgs/v4l2-relayd {
        inherit (prev) lib stdenv v4l2-relayd;
      };
    })
  ];

  services.v4l2-relayd.instances = {
    webcam = relay {
      label = "Webcam";
      camera = webcamId;
      width = 1280;
      height = 720;
      framerate = 30;
    };
    ir = relay {
      label = "IR Camera";
      camera = irId;
      width = 552;
      height = 360;
      framerate = 24;
    };
  };

  services.pipewire.wireplumber.extraConfig."50-hide-v4l2loopback" = {
    "monitor.v4l2.rules" = [
      {
        # node level, see 50-hide-camss-v4l2 in aspire14.nix
        matches = [ { "api.v4l2.cap.driver" = "v4l2 loopback"; } ];
        actions.update-props."node.disabled" = true;
      }
    ];
  };
}
