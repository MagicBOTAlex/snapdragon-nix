# aux-bridge (drivers/gpu/drm/bridge/aux-bridge.c) rebuilt out of tree with
# patch 2656, which enables runtime PM on the aux bridge child device. Without
# it the child sits in the USB PHY power domains without runtime PM and they
# can never power off (docs/features.md).
#
# The QMP combo PHY driver registers this bridge, and phy_qcom_qmp_combo is in
# the initrd (Tokor0's x1p module), so aux_bridge goes into the initrd as a
# dependency. The initrd's module closure is resolved by modprobe on the
# aggregated module tree, which prefers updates/, so the initrd gets this copy
# too. If 2656 stops applying, nothing is installed and the stock module is
# used (the PHY power domains then stay on, as before the patch).
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "aux-bridge";
  inherit disabledGroups;
  dirs = [ "drivers/gpu/drm/bridge" ];
  # Only this driver, not every bridge driver of the config.
  kbuild."drivers/gpu/drm/bridge" = "obj-m += aux-bridge.o";
  kos = [ "aux-bridge.ko" ];
  configFlags = [ "DRM_AUX_BRIDGE" ];
  w1 = true;
  description = "aux-bridge with runtime PM (replacement module)";
}
