# Kernel: the Tokor0 x1p42100 tree plus this platform's patches and config trim.
# Built natively on the device and cross-compiled from an x86_64 builder
# (../kernel/build-pkgs.nix), so the same flake works on both.
{ inputs, lib, ... }:
let
  system = "aarch64-linux";
  # native on the device, cross from an x86_64 builder (../kernel/build-pkgs.nix)
  pkgs = import ../kernel/build-pkgs.nix { inherit inputs; };

  upstream = (
    (import "${inputs.x1p42100-nixos}/modules/x1p42100.nix" {
      inputs = inputs.x1p42100-nixos.inputs;
      withSystem = throw "unused";
    })
    .perSystem
    {
      inherit pkgs lib;
    }
  ).packages.x1p-linux;

  trim = import ../kernel/kernel-trim.nix { inherit lib; };

  kernel = upstream.override (old: {
    kernelPatches = old.kernelPatches ++ [
      {
        # eDP was driven at 6 bpc after boot, before the link caps were read.
        name = "drm-msm-dp-edp-bpp";
        patch = ../patches/2621-drm-msm-dp-recompute-the-eDP-bpp-once-the-link-caps-are-known.patch;
      }
      {
        # Runtime interface vtotal update, driven by the CRTC VRR_ENABLED property.
        name = "drm-msm-dpu-runtime-vtotal-vrr";
        patch = ../patches/2626-drm-msm-dpu-runtime-vtotal-vrr-prototype.patch;
      }
      {
        # The connector advertises the panel's 30-120 Hz range (vrr_capable).
        name = "drm-msm-dp-edp-vrr-capable";
        patch = ../patches/2624-drm-msm-dp-publish-eDP-VRR-capability-from-the-EDID-range.patch;
      }
      {
        # pinmux-pins oopsed on an out-of-range group selector.
        name = "pinctrl-qcom-msm-group-bounds";
        patch = ../patches/2622-pinctrl-qcom-msm-bound-check-the-group-selector.patch;
      }
      {
        # Front camera sensor.
        name = "media-i2c-ov05c10";
        patch = ../patches/2560-media-i2c-Add-OV05C10-camera-sensor-driver.patch;
      }
      {
        # CAMSS resources for this SoC.
        name = "media-qcom-camss-x1p42100";
        patch = ../patches/2561-media-qcom-camss-Add-support-for-X1P42100-CAMSS.patch;
      }
      {
        # Charge limit can be turned off again; capacity is reported.
        name = "power-supply-qcom-battmgr-charge-control";
        patch = ../patches/2570-power-supply-qcom_battmgr-Fix-disabling-the-charge-l.patch;
      }
      {
        name = "power-supply-qcom-battmgr-x1e-capacity";
        patch = ../patches/2571-power-supply-qcom_battmgr-Report-capacity-on-X1E8010.patch;
      }
    ]
    # Hibernation (S4) fixes, see docs/hibernate.md. Each one is a no-op
    # outside hibernation except 2638, which only takes effect with the
    # linux,gic-lpi-tables reserved region from dts/aspire14-gic-lpi.dtsi.
    ++ map (p: { name = p; patch = ../patches + "/${p}.patch"; }) [
      "2631-ASoC-qcom-q6dsp-lpass-clocks-set-drvdata-before-registering"
      "2633-pinctrl-qcom-save-and-restore-TLMM-across-hibernation"
      "2634-serial-qcom-geni-redo-port-setup-after-hibernation-restore"
      "2636-irqchip-gic-v3-its-replay-mappings-on-resume"
      "2637-irqchip-gic-v3-its-preallocate-msi-map-device-tables"
      "2638-irqchip-gic-v3-its-fixed-region-for-LPI-tables"
      "2639-PM-hibernate-flush-disk-cache-after-writing-the-image"
      "2640-watchdog-sbsa_gwdt-sync-hardware-state-on-resume-restore"
      "2641-drm-msm-adreno-redo-one-time-setup-after-hibernation-restore"
    ];
    structuredExtraConfig = old.structuredExtraConfig // {
      VIDEO_OV05C10 = lib.kernel.module;
    } // trim;
  });
in
{
  flake.packages.${system}.kernel = kernel;
  # Same derivation, exposed for evaluation from an x86_64 builder.
  flake.packages.x86_64-linux.kernel = kernel;
}
