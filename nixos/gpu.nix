# GPU compute / API tooling for the Adreno X1-45 (notes/gpu-features.md).
#
# Mesa 26.2.3 already ships turnip (Vulkan 1.4), freedreno (GL 4.6 / GLES 3.2)
# and zink. What was missing is the OpenCL ICD: nixpkgs builds rusticl with
# freedreno enabled by default ("auto" drivers), but it lives in mesa's separate
# `opencl` output, which hardware.graphics doesn't install. With it in
# extraPackages the ICD lands in /run/opengl-driver/etc/OpenCL/vendors, where
# nixpkgs' ocl-icd looks. RUSTICL_ENABLE is not needed for freedreno (tested:
# clinfo lists "Adreno X1-45" on the rusticl platform without it).
{ pkgs, ... }:
{
  hardware.graphics = {
    enable = true;
    extraPackages = [ pkgs.mesa.opencl ];
  };

  environment.systemPackages = with pkgs; [
    vulkan-tools # vulkaninfo, vkcube
    clinfo
    drm_info     # KMS properties/planes, read-only
  ];
}
