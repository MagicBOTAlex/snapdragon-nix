# Package set the kernel and the out-of-tree modules are built with.
#
# On the device (aarch64) this is plain nixpkgs: a native build. Evaluated
# with --impure on an x86_64 machine it is the cross set instead, so a desktop
# builds the kernel with a cross compiler in minutes rather than under
# emulation, and the result is copied over with `nix copy`. The cross kernel
# has a different store path than the native one; the rest of the system is
# identical. Pure evaluation always gives the native set.
{ inputs }:
if (builtins ? currentSystem) && builtins.currentSystem == "x86_64-linux" then
  inputs.nixpkgs.legacyPackages.x86_64-linux.pkgsCross.aarch64-multiplatform
else
  inputs.nixpkgs.legacyPackages.aarch64-linux
