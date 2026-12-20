# v4l2-relayd allowed on aarch64 (../../nixos/v4l2-cameras.nix).
#
# Why: nixpkgs lists v4l2-relayd for x86_64 only, since it comes with Intel's
# IPU6 stack, but it is plain C and GStreamer and builds and runs on aarch64.
# Only meta.platforms changes, so the derivation is nixpkgs' own; no patch.
#
# On a v4l2-relayd update: check that it still builds on aarch64 and that the
# "Webcam" and "IR Camera" loopback devices stream. When nixpkgs lists aarch64
# itself this override can go (a second warning says so).
{ lib, stdenv, v4l2-relayd }:
let
  patchedFor = "0.1.5";
  guard = import ../version-guard.nix { inherit lib; } {
    name = "v4l2-relayd";
    package = v4l2-relayd;
    inherit patchedFor;
    check = "Check that it still builds on aarch64 and that the Webcam and IR Camera loopback devices stream.";
  };
  upstreamHasIt = lib.meta.availableOn stdenv.hostPlatform v4l2-relayd;
in
lib.warnIf upstreamHasIt
  "snapdragon-nix: nixpkgs now lists v4l2-relayd for ${stdenv.hostPlatform.system}; the platforms override in pkgs/v4l2-relayd can be removed."
  (
    guard (
      v4l2-relayd.overrideAttrs (old: {
        meta = old.meta // {
          platforms = lib.platforms.linux;
        };
      })
    )
  )
