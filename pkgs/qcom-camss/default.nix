# The Qualcomm camera subsystem driver (drivers/media/platform/qcom/camss)
# rebuilt out of tree with the camera group's patches:
#   2561  CAMSS resources for X1P42100 (Wenmeng Liu), without which neither
#         camera has a capture pipeline on this SoC
#   2563  unpacked Y10 on the 680 CSID and S_FMT following the pipeline, so
#         the IR camera is a plain V4L2 Y10 device
# Keeping them here means a kernel bump does not need them rebased first.
#
# The directory is the whole driver (one multi-file module, qcom-camss.ko), so
# its own Makefile is used. The module is not in the initrd. If a patch stops
# applying, nothing is installed and the stock driver is used: the system
# boots as before, but the cameras do not work until the patch is rebased.
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "qcom-camss";
  inherit disabledGroups;
  dirs = [ "drivers/media/platform/qcom/camss" ];
  kos = [ "qcom-camss.ko" ];
  configFlags = [ "VIDEO_QCOM_CAMSS" ];
  w1 = true;
  description = "qcom-camss with X1P42100 support and the IR camera's Y10 path (replacement module)";
}
