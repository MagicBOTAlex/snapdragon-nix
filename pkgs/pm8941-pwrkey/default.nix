# The PMIC power key driver (drivers/input/misc/pm8941-pwrkey.c) rebuilt out
# of tree with patch 2660, which ignores a release-only glitch on KPDPWR. On
# this laptop the Fn key produces that glitch, and without the patch it became
# a synthetic power-key press that powered the machine off. The filter only
# acts when the device tree asks for it (dts/aspire14-pwrkey-quirk.dtso).
#
# The kernel builds the driver as a module for this (kernel/mk-kernel.nix);
# udev loads it from the DT node in stage 2. If 2660 stops applying, nothing is
# installed and the stock module is used, and the Fn glitch can power the
# machine off again, so rebase it before deploying such a build.
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "pm8941-pwrkey";
  inherit disabledGroups;
  dirs = [ "drivers/input/misc" ];
  # Only this driver, not every misc input driver of the config.
  kbuild."drivers/input/misc" = "obj-m += pm8941-pwrkey.o";
  kos = [ "pm8941-pwrkey.ko" ];
  configFlags = [ "INPUT_PM8941_PWRKEY" ];
  w1 = true;
  description = "pm8941-pwrkey with the release-only glitch filter (replacement module)";
}
