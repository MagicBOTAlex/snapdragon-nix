# GPU monitoring for the Adreno X1-45 (msm DRM driver), notes/btop-gpu.md.
#
# btop 1.4.7 only knows NVML / ROCm SMI / Intel. The local patch adds a
# "qualcomm" backend fed by devfreq, thermal zones and DRM fdinfo (no root).
# btop has no system-wide config file, so the GPU box itself is toggled per
# user: press 5 (gpu0), or put "gpu0" in shown_boxes in ~/.config/btop/btop.conf.
# The CPU box shows the GPU line automatically (show_gpu_info = "Auto").
{ pkgs, ... }:
{
  nixpkgs.overlays = [
    (final: prev: {
      btop = prev.btop.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          ../patches/btop/0001-linux-add-Qualcomm-Adreno-msm-GPU-support.patch
          ../patches/btop/0002-linux-show-the-Qualcomm-Hexagon-NPU-CDSP-next-to-the-GPUs.patch
        ];
      });
    })
  ];

  environment.systemPackages = [
    pkgs.btop
    # Fallback: nvtop reads the same fdinfo keys and has had msm support since 3.1.
    pkgs.nvtopPackages.msm
  ];
}
