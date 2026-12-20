# The msm DRM driver (drivers/gpu/drm/msm: display, DisplayPort/eDP and the
# Adreno GPU, one module msm.ko) rebuilt out of tree with the series.nix
# entries marked where = "module:msm":
#   2621  eDP bpp recomputed once the link caps are known (else 6 bpc)
#   2626  runtime VRR: interface vtotal update from the CRTC VRR_ENABLED property
#   2630  core clock charged per layer mixer (MDP at 172 MHz instead of 325)
#   2624  the eDP connector publishes the panel's VRR range (vrr_capable)
#   2655  EXPERIMENTAL debugfs force_hpd on the DP connector (group experimental)
#   2641  Adreno one-time setup redone after a hibernation restore
# 2649 (DP clocks after a restore) stays in the kernel, because it changes the
# clock core, which is built in.
#
# The directory is the whole driver, so its own Makefile is used. It
# generates the register headers (generated/*.xml.h) and the performance
# counter tables from registers/*.xml with registers/gen_header.py at build
# time, so python3 is needed on the build machine. The trace headers include
# themselves again through ../../drivers/gpu/drm/msm (traceInclude).
#
# msm is in the initrd (Tokor0's x1p module lists msm and panel_edp in
# boot.initrd.availableKernelModules). The initrd's module closure is resolved
# by modprobe on the aggregated module tree, which prefers updates/, so the
# initrd gets this copy too. If a patch stops applying, nothing is installed
# and the stock msm module is used: the display and GPU work, but without
# these fixes (6 bpc eDP after boot, no VRR, a faster MDP clock, a dead GPU
# after a restore from hibernation).
{ lib, stdenv, kernel, patchutils, python3, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "msm";
  inherit disabledGroups;
  dirs = [ "drivers/gpu/drm/msm" ];
  kos = [ "msm.ko" ];
  configFlags = [ "DRM_MSM" ];
  extraNativeBuildInputs = [ python3 ];
  # msm_disp_snapshot.h includes ../../../drm_crtc_internal.h.
  files = [ "drivers/gpu/drm/drm_crtc_internal.h" ];
  traceInclude = true;
  w1 = true;
  description = "msm DRM driver with the display, VRR and GPU hibernation patches (replacement module)";
}
