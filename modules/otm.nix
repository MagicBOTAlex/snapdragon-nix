# Out-of-tree kernel modules for this platform.
{ inputs, config, ... }:
let
  system = "aarch64-linux";
  # native on the device, cross from an x86_64 builder (../kernel/build-pkgs.nix)
  pkgs = import ../kernel/build-pkgs.nix { inherit inputs; };
  kernel = config.flake.packages.${system}.kernel;
in
{
  flake.packages.${system} = import ../kernel/out-of-tree.nix { inherit pkgs kernel; };
}
