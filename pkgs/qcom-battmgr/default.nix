# qcom_battmgr rebuilt out of tree with patches 2570 (charge limit can be
# turned off again), 2571 (capacity reported on X1E80100) and 2572 (padded
# Pascal-style model_name), without rebuilding the kernel.
#
# kernel/replacement-module.nix takes drivers/power/supply from kernel.src,
# applies the kernel's own patch hunks for it (none today, so it is the
# stock source) and then the series.nix entries with
# where = "module:qcom-battmgr". The .ko goes to lib/modules/<ver>/updates/,
# which depmod prefers over kernel/, so modprobe (and the initrd, if it ever
# ships the module) picks this copy. If one of the patches stops applying,
# nothing is installed and the stock in-tree driver is used: the battery
# still works, but without these three fixes.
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
  w1 = true;
  description = "qcom_battmgr with the charge-limit, capacity and model-name fixes (replacement module)";
}
