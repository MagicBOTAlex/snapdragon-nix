# The Qualcomm iris video codec driver (drivers/media/platform/qcom/iris)
# rebuilt out of tree with patch 2650, which reloads the codec firmware on the
# first open after a hibernation restore. Without it every open of the
# decoder or encoder fails until the next reboot once the machine has been
# restored from hibernation (docs/hibernate.md).
#
# The directory is the whole driver (one module, qcom-iris.ko), so its own
# Makefile is used. If 2650 stops applying, nothing is installed and the
# stock driver is used: video decoding works, except after a restore.
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "qcom-iris";
  inherit disabledGroups;
  dirs = [ "drivers/media/platform/qcom/iris" ];
  kos = [ "qcom-iris.ko" ];
  configFlags = [ "VIDEO_QCOM_IRIS" ];
  w1 = true;
  description = "qcom-iris with the firmware reload after hibernation (replacement module)";
}
