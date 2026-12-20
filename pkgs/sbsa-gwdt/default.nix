# The SBSA generic watchdog driver (drivers/watchdog/sbsa_gwdt.c) rebuilt out
# of tree with patch 2640, which stops the watchdog for suspend and
# hibernation and puts the hardware back in the driver's state on resume and
# restore. Without it a watchdog started by systemd resets the machine about
# 30 s after a hibernation restore (docs/hibernate.md, nixos/watchdog.nix).
#
# The kernel builds the driver as a module for this (kernel/mk-kernel.nix);
# udev loads it from the DT node and systemd arms it in stage 2. If 2640 stops
# applying, nothing is installed and the stock module is used: the watchdog
# works, but hibernation does not survive the restore.
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "sbsa-gwdt";
  inherit disabledGroups;
  dirs = [ "drivers/watchdog" ];
  # Only this driver, not every watchdog driver of the config.
  kbuild."drivers/watchdog" = "obj-m += sbsa_gwdt.o";
  kos = [ "sbsa_gwdt.ko" ];
  configFlags = [ "ARM_SBSA_WATCHDOG" ];
  w1 = true;
  description = "sbsa_gwdt with the suspend/restore state sync (replacement module)";
}
