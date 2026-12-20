# The CPUCP mailbox driver (drivers/mailbox/qcom-cpucp-mbox.c) rebuilt out of
# tree with patch 2635b, which re-programs the receive map and the channel
# enables after a hibernation restore. Without it SCMI to the CPUCP (CPU
# frequency) times out after a restore (docs/hibernate.md).
#
# 2635b is the CPUCP half of what was patch 2635. The IPCC half (2635) stays
# in the kernel, because the IPCC driver is built in (CONFIG_QCOM_IPCC=y).
# If 2635b stops applying, nothing is installed and the stock module is used.
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "qcom-cpucp-mbox";
  inherit disabledGroups;
  dirs = [ "drivers/mailbox" ];
  # Only this driver, not every mailbox driver of the config.
  kbuild."drivers/mailbox" = "obj-m += qcom-cpucp-mbox.o";
  kos = [ "qcom-cpucp-mbox.ko" ];
  configFlags = [ "QCOM_CPUCP_MBOX" ];
  w1 = true;
  description = "qcom-cpucp-mbox with the restore after hibernation (replacement module)";
}
