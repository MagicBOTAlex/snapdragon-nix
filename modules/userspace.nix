# Patched userspace programs (../pkgs/*), as flake packages. The NixOS modules
# in ../nixos build the system's copies from the same files, so these are the
# derivations the system uses (with the system's nixpkgs). Each records the
# version its patch was made for and warns at evaluation when nixpkgs differs
# (../pkgs/version-guard.nix).
{ inputs, ... }:
let
  system = "aarch64-linux";
  pkgs = inputs.nixpkgs.legacyPackages.${system};
  inherit (pkgs) lib;
  packages = {
    btop = import ../pkgs/btop { inherit lib; inherit (pkgs) btop; };
    ffmpeg-iris = import ../pkgs/ffmpeg-iris { inherit lib; inherit (pkgs) ffmpeg; };
    libcamera-mono = import ../pkgs/libcamera { inherit lib; inherit (pkgs) libcamera; };
    v4l2-relayd = import ../pkgs/v4l2-relayd { inherit lib; inherit (pkgs) stdenv v4l2-relayd; };
    llama-cpp-oryon = pkgs.callPackage ../pkgs/llama-cpp-oryon.nix { };
  };
in
{
  flake.packages.${system} = packages;
  # Same derivations, exposed for evaluation from an x86_64 builder.
  flake.packages.x86_64-linux = packages;
}
