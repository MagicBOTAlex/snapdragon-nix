# Package set the kernel and the out-of-tree modules are built with.
#
# On the device (aarch64) this is plain nixpkgs: a native build. Evaluated
# with --impure on an x86_64 machine it is the cross set instead, so a desktop
# builds the kernel with a cross compiler in minutes rather than under
# emulation, and the result is copied over with `nix copy`. The cross kernel
# has a different store path than the native one; the rest of the system is
# identical. Pure evaluation always gives the native set.
#
# SNAPDRAGON_CROSS=1 (with --impure) selects the cross set on the device too.
# Its derivations are the same ones an x86_64 machine builds, so with that
# machine as a remote builder the device gets the kernel and modules from it
# instead of compiling them (the device's `nrb` does this when the desktop is
# reachable). Without such a builder those derivations cannot be built on the
# device: leave the variable unset there and the native set is used.
{ inputs }:
let
  impure = builtins ? currentSystem;
  cross = impure
    && (builtins.currentSystem == "x86_64-linux" || builtins.getEnv "SNAPDRAGON_CROSS" == "1");
in
if cross then
  inputs.nixpkgs.legacyPackages.x86_64-linux.pkgsCross.aarch64-multiplatform
else
  inputs.nixpkgs.legacyPackages.aarch64-linux
