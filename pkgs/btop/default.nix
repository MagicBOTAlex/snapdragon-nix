# btop with a Qualcomm Adreno (msm DRM) GPU backend and the Hexagon NPU shown
# next to the GPUs (../../nixos/btop.nix, lab/notes/btop-gpu.md).
#
# Why: btop only knows NVML, ROCm SMI and Intel, so the X1-45 had no GPU box.
# Patch 0001 adds a "qualcomm" backend fed by devfreq, thermal zones and DRM
# fdinfo (no root); 0002 lists the CDSP (NPU) as a pseudo-GPU. Both are local
# patches of this repo, not submitted upstream.
#
# On a btop update: the patches touch src/btop_config.cpp, src/btop_menu.cpp
# and src/linux/btop_collect.cpp. If they still apply, check that the GPU box
# (key 5) shows the Adreno clock, load and temperature and the NPU line.
{ lib, btop }:
let
  patchedFor = "1.4.7";
  guard = import ../version-guard.nix { inherit lib; } {
    name = "btop";
    package = btop;
    inherit patchedFor;
    check = "Check that patches/btop/0001 and 0002 still apply and that the GPU box (key 5) shows the Adreno and the NPU.";
  };
in
guard (
  btop.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../../patches/btop/0001-linux-add-Qualcomm-Adreno-msm-GPU-support.patch
      ../../patches/btop/0002-linux-show-the-Qualcomm-Hexagon-NPU-CDSP-next-to-the-GPUs.patch
    ];
  })
)
