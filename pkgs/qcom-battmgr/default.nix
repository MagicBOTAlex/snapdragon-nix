# qcom_battmgr rebuilt out of tree with patches/2572 (padded Pascal-style
# model_name), without rebuilding the kernel.
#
# kernel/replacement-module.nix takes drivers/power/supply from kernel.src,
# applies every kernelPatches hunk for it (2570/2571, so the source matches the
# in-tree module) and then the series.nix entries with
# where = "module:qcom-battmgr" (2572). The .ko goes to
# lib/modules/<ver>/updates/, which depmod prefers over kernel/, so modprobe
# (and the initrd, if it ever ships the module) picks this copy. If 2572 stops
# applying, nothing is installed and the stock in-tree driver is used.
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "qcom-battmgr";
  inherit disabledGroups;
  dirs = [ "drivers/power/supply" ];
  # Only this driver: the directory's Makefile would build every =m power
  # supply driver of the config.
  kbuild."drivers/power/supply" = "obj-m += qcom_battmgr.o";
  kos = [ "qcom_battmgr.ko" ];
  configFlags = [ "BATTERY_QCOM_BATTMGR" ];
  description = "qcom_battmgr with the padded Pascal-string fix (replacement module)";
}
