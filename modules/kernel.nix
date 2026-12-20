# Kernel: Tokor0's x1p42100 kernel derivation and config
# (github.com/Tokor0/x1p42100-nixos, modules/x1p42100.nix) on Jens Glathe's
# linux_ms_dev_kit tree (the linux-src input), plus this platform's patches
# and config trim.
# Built natively on the device and cross-compiled from an x86_64 builder
# (../kernel/build-pkgs.nix), so the same flake works on both.
{ inputs, lib, ... }:
let
  system = "aarch64-linux";
  # native on the device, cross from an x86_64 builder (../kernel/build-pkgs.nix)
  pkgs = import ../kernel/build-pkgs.nix { inherit inputs; };

  # The version of the linux-src tree. Tokor0's module hardcodes its own copy;
  # the override below replaces it with this one, so a kernel bump is
  # `nix flake update linux-src` plus this string. Checked against the
  # source's Makefile so a bump cannot leave it stale.
  kernelVersion = "7.3.3";
  srcVersion =
    let
      lines = lib.splitString "\n" (builtins.readFile "${inputs.linux-src}/Makefile");
      field =
        name:
        lib.findFirst (v: v != null) (throw "linux-src Makefile has no ${name}") (
          map (l: lib.mapNullable builtins.head (builtins.match "${name} =[ ]*(.*)" l)) lines
        );
    in
    "${field "VERSION"}.${field "PATCHLEVEL"}.${field "SUBLEVEL"}${field "EXTRAVERSION"}";

  # Tokor0's module, given his own inputs. His nixpkgs and linux-src follow
  # ours (flake.nix), so it builds from the pins in this flake.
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

  ccache = builtins.getEnv "SNAPDRAGON_CCACHE" != "";
  ccacheCC =
    let
      cc = "${pkgs.stdenv.cc}/bin/${pkgs.stdenv.cc.targetPrefix}cc";
    in
    pkgs.buildPackages.writeShellScript "ccache-cc" ''
      export CCACHE_DIR=/var/cache/ccache CCACHE_UMASK=007 CCACHE_COMPRESS=1
      export CCACHE_COMPILERCHECK=content CCACHE_MAXSIZE=20G
      export CCACHE_SLOPPINESS=include_file_mtime,include_file_ctime,time_macros
      [ -w "$CCACHE_DIR" ] || exec ${cc} "$@"
      exec ${pkgs.buildPackages.ccache}/bin/ccache ${cc} "$@"
    '';

  kernel = upstream.override (old: {
    version =
      assert lib.assertMsg (kernelVersion == srcVersion)
        "modules/kernel.nix: kernelVersion ${kernelVersion} does not match linux-src (${srcVersion})";
      kernelVersion;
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
        # Core clock per layer mixer: the 2-mixer eDP mode runs the MDP at 172 MHz, not 325.
        name = "drm-msm-dpu-lm-split-clk";
        patch = ../patches/2630-drm-msm-dpu-charge-the-core-clock-per-layer-mixer.patch;
      }
      # DSP speaker protection (SP + SP_VI with V/I feedback), patches by
      # Kirill Mitrofanov <kmitrqq@gmail.com> from justririll/x1e-speakers
      # (commit 83c4f1f, GPL-2.0-only; no Signed-off-by in the originals),
      # kept verbatim. 0005 supersedes our former 2632. 0008/0009 (DRE PA gain,
      # volume-limit bypass) are left out on purpose, so the gain caps stay;
      # 0010 is not needed while V/I runs at 48 kHz.
      {
        # wsa884x VISENSE port: both channels (V and I).
        name = "asoc-wsa884x-visense-2ch";
        patch = ../patches/2661-ASoC-codecs-wsa884x-enable-both-V-and-I-channels-of-.patch;
      }
      {
        # wsa884x "SPKR VI" capture DAI with its own TX SoundWire stream.
        name = "asoc-wsa884x-vi-capture-dai";
        patch = ../patches/2662-ASoC-codecs-wsa884x-add-V-I-sense-feedback-capture-D.patch;
      }
      {
        # q6apm-dai: S32_LE capture (V and I packed in one 32-bit word).
        name = "asoc-q6apm-dai-s32-capture";
        patch = ../patches/2663-ASoC-qcom-q6apm-dai-allow-S32_LE-capture.patch;
      }
      {
        # Topology module config blobs sent to every module (after the driver's params).
        name = "asoc-audioreach-module-cfg-any";
        patch = ../patches/2664-ASoC-qcom-audioreach-send-topology-module-config-to-.patch;
      }
      {
        # Blob size fix (supersedes our 2632) and one SET_CFG per param.
        name = "asoc-audioreach-module-cfg-fix";
        patch = ../patches/2665-ASoC-qcom-topology-fix-module-config-blob-handling.patch;
      }
      {
        # Control links (SP_VI -> SP, intent 0x08001204) from topology tokens 277..280.
        name = "asoc-audioreach-ctrl-links";
        patch = ../patches/2666-ASoC-qcom-audioreach-add-module-control-links.patch;
      }
      {
        # SP_VI channel map [2,1,4,3] (Isense low half, Vsense high half).
        name = "asoc-audioreach-sp-vi-chmap";
        patch = ../patches/2667-ASoC-qcom-audioreach-fix-speaker-protection-VI-chann.patch;
      }
      {
        # EXPERIMENT: <DP connector>/force_hpd in debugfs, to train the HDMI bridge with no monitor.
        name = "drm-msm-dp-force-hpd";
        patch = ../patches/2655-drm-msm-dp-EXPERIMENTAL-debugfs-force-hpd.patch;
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
        # IR camera sensor (Himax HM1092, face-authentication camera).
        name = "media-i2c-hm1092";
        patch = ../patches/2562-media-i2c-hm1092-Add-Himax-HM1092-mono-NIR-sensor-driver.patch;
      }
      {
        # CAMSS resources for this SoC.
        name = "media-qcom-camss-x1p42100";
        patch = ../patches/2561-media-qcom-camss-Add-support-for-X1P42100-CAMSS.patch;
      }
      {
        # USB PHY power domains could never power off: the aux bridge child sat in
        # them without runtime PM.
        name = "drm-bridge-aux-bridge-runtime-pm";
        patch = ../patches/2656-drm-bridge-aux-bridge-enable-runtime-PM.patch;
      }
      {
        # IR camera as plain V4L2 Y10: CSID unpacks, S_FMT follows the pipeline.
        name = "media-qcom-camss-y10-unpacked";
        patch = ../patches/2563-media-qcom-camss-unpacked-Y10-and-S_FMT-following-the-pipeline.patch;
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
      "2635-mailbox-qcom-ipcc-cpucp-re-enable-signals-after-hibernation-restore"
      "2636-irqchip-gic-v3-its-replay-mappings-on-resume"
      "2637-irqchip-gic-v3-its-preallocate-msi-map-device-tables"
      "2638-irqchip-gic-v3-its-fixed-region-for-LPI-tables"
      "2639-PM-hibernate-flush-disk-cache-after-writing-the-image"
      "2640-watchdog-sbsa_gwdt-sync-hardware-state-on-resume-restore"
      "2641-drm-msm-adreno-redo-one-time-setup-after-hibernation-restore"
      "2642-irqchip-gic-v3-restore-distributor-state-after-hibernation"
      "2643-ASoC-codecs-wcd938x-remove-the-irq-domain-on-unbind"
      "2644-soundwire-qcom-dispose-of-the-irq-mapping-on-remove"
      "2646-soundwire-qcom-disable-runtime-pm-on-remove"
      "2648-ASoC-qcom-q6apm-complete-the-unmap-command-with-its-own-opcode"
      "2649-clk-qcom-reprogram-the-DP-RCGs-after-hibernation-restore"
      "2650-media-iris-reload-the-firmware-after-hibernation-restore"
      "2651-reset-gpio-keep-the-reset-gpio-device-across-a-rebind-of-the-GPIO-provider"
      "2652-pinctrl-qcom-spmi-gpio-restore-the-pads-after-hibernation"
      "2653-spmi-pmic-arb-program-the-interrupt-types-again-after-hibernation"
      "2654-irqchip-qcom-pdc-restore-the-configuration-after-hibernation"
      "2660-input-pm8941-pwrkey-skip-release-only-glitch"
    ];
    structuredExtraConfig = old.structuredExtraConfig // {
      VIDEO_OV05C10 = lib.kernel.module;
      VIDEO_HM1092 = lib.kernel.module;
    } // trim;
  } // lib.optionalAttrs ccache {
    # Faster rebuilds on a builder: compile through ccache. Opt-in and impure
    # (SNAPDRAGON_CCACHE=1 with --impure); the builder needs /var/cache/ccache
    # (group nixbld, writable) in nix's extra-sandbox-paths, otherwise the
    # wrapper just runs the compiler. A different derivation than the normal one.
    extraMakeFlags = (old.extraMakeFlags or [ ]) ++ [ "CC=${ccacheCC}" ];
  });
in
{
  flake.packages.${system}.kernel = kernel;
  # Same derivation, exposed for evaluation from an x86_64 builder.
  flake.packages.x86_64-linux.kernel = kernel;
}
