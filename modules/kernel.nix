# Kernel: Tokor0's x1p42100 kernel derivation and config
# (github.com/Tokor0/x1p42100-nixos, modules/x1p42100.nix) on Jens Glathe's
# linux_ms_dev_kit tree (the linux-src input), plus this platform's patches
# (../patches/series.nix) and config trim. The derivation itself is in
# ../kernel/mk-kernel.nix.
{ inputs, lib, ... }:
let
  system = "aarch64-linux";
  mkKernel = import ../kernel/mk-kernel.nix { inherit inputs lib; };
  kernel = mkKernel { };
in
{
  flake.packages.${system}.kernel = kernel;
  # Same derivation, exposed for evaluation from an x86_64 builder.
  flake.packages.x86_64-linux.kernel = kernel;

  # mkKernel { disabledGroups = [ "experimental" ]; } builds the kernel without
  # those patch groups (docs/patches.md). Usable without NixOS; the NixOS
  # module's snapdragon.kernel.disabledPatchGroups goes through it too.
  flake.lib.mkKernel = mkKernel;
}
