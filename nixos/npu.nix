# NPU / CDSP (Hexagon v73 NSP) userspace: Qualcomm FastRPC + the DSP-side
# shells/skels from the vendor firmware tree. Kernel side (remoteproc cdsp,
# fastrpc.ko, /dev/fastrpc-cdsp{,-secure}) already works.
{ config, pkgs, lib, ... }:
let
  fastrpc = pkgs.callPackage ../pkgs/fastrpc.nix { };

  # The DSP-side files MUST come from the same CDSP build as the firmware the
  # kernel boots (qcom/x1p42100/ACER/A14-11M/qccdsp8380.mbn from
  # the vendor firmware tree, installed by aspire14.nix's acerFirmware).
  # Deployed (checked 2026-12-02, sha256 4387fa1a...): CDSP.HT.2.9.c1-00046.
  # The matching DSP-side set is the CDSP folder of the same release
  # (30.0.0140.1000) in the vendor firmware tree. A different release needs
  # the mbn and the dtbs to move with it.
  cdspBuild = "CDSP.HT.2.9.c1-00046-HAMOA-1";

  # Proprietary, gitignored, read with --impure (like acerFirmware).
  cdspDriverDir = builtins.path {
    path = config.snapdragon.firmware.path + "/drivers/qcnspmcdm_ext_cdsp8380.inf_arm64_1b18f9dc06e2d351/CDSP";
    name = "acer-cdsp-dsp-side";
  };
  deployedCdspMbn = builtins.path {
    path = config.snapdragon.firmware.path + "/lib/firmware/qcom/x1p42100/ACER/A14-11M/qccdsp8380.mbn";
    name = "acer-qccdsp8380.mbn";
  };

  # fastrpc_shell_3 / fastrpc_shell_unsigned_3, sysmon/benchmark skels,
  # libc++ for the DSP, etc. Hexagon ELF (e_machine 164): no fixup/strip
  # (runCommand has no fixupPhase). The build fails if the shells and the
  # deployed firmware are not from the same CDSP build.
  cdspDsp = pkgs.runCommand "acer-a14-cdsp-dsp-libs" { } ''
    for f in ${deployedCdspMbn} ${cdspDriverDir}/fastrpc_shell_3 ${cdspDriverDir}/fastrpc_shell_unsigned_3; do
      if ! grep -aq "${cdspBuild}" "$f"; then
        echo "CDSP build mismatch: $f is not ${cdspBuild}" >&2
        exit 1
      fi
    done
    mkdir -p $out
    cp ${cdspDriverDir}/* $out/
  '';

  # Uncompressed copy of the deployed CDSP image, only for fastrpc-healthcheck's
  # firmware-vs-shell build-ID comparison (NixOS firmware is .zst).
  healthcheckFw = pkgs.runCommand "acer-a14-cdsp-fw-uncompressed" { } ''
    mkdir -p $out/qcom/x1p42100/ACER/A14-11M
    cp ${deployedCdspMbn} $out/qcom/x1p42100/ACER/A14-11M/qccdsp8380.mbn
  '';

  dspDir = "/etc/qcom/dsp/cdsp";

  # cdsprpcd serves the CDSP root PD's file/listener calls (e.g. when the DSP
  # loads skels on behalf of the root PD). User-PD compute (fastrpc_test, QNN)
  # serves its own file reads from inside the client process, so it shouldn't
  # need it. Not started at boot until it's been tried by hand once.
  cdsprpcdAtBoot = false;
in
{
  config = lib.mkIf (config.snapdragon.firmware.path != null) {
  environment.systemPackages = [ fastrpc ];

  users.groups.fastrpc = { };

  # Non-secure nodes to the fastrpc group (like upstream's 60-fastrpc.rules);
  # -secure nodes stay root-only (signed PDs / cdsprpcd). No dma_heap on this
  # kernel today; the rule is there for when one appears (libcdsprpc prefers
  # /dev/dma_heap/system, else falls back to the fastrpc ALLOC_DMA_BUFF ioctl).
  services.udev.extraRules = ''
    SUBSYSTEM=="misc", KERNEL=="fastrpc-cdsp", GROUP="fastrpc", MODE="0660", TAG+="systemd"
    SUBSYSTEM=="misc", KERNEL=="fastrpc-cdsp-secure", TAG+="systemd"
    SUBSYSTEM=="misc", KERNEL=="fastrpc-adsp", GROUP="fastrpc", MODE="0660"
    SUBSYSTEM=="dma_heap", KERNEL=="system", GROUP="fastrpc", MODE="0660"
  '';

  # /etc/qcom/dsp is compiled into libcdsprpc as a default search dir
  # (pkgs/fastrpc.nix); the lib tries <dir>/cdsp/<name> first.
  environment.etc."qcom/dsp/cdsp".source = cdspDsp;
  environment.etc."qcom/firmware".source = healthcheckFw;

  # Board entry for fastrpc's YAML config (Docs/conf_guideline.md, schema
  # Docs/schemas/fastrpc-config-schema.yaml). The machine name must equal
  # /sys/firmware/devicetree/base/model; DSP_LIBRARY_PATH is relative to the
  # config base dir (/etc/qcom), so "dsp" -> /etc/qcom/dsp/<subsystem>/.
  # fastrpc-healthcheck needs it to find the shells (SignedPD/UnsignedPD,
  # build-ID match); libcdsprpc uses it as an extra search dir. CDSP_ARCH is
  # only a fallback for kernels without the ARCH_VER capability.
  # mode = copy, not a symlink: libcdsprpc's conf.d scan only accepts DT_REG.
  environment.etc."qcom/conf.d/aspire14.yaml" = {
    mode = "0444";
    text = ''
      machines:
        Acer Aspire 14 AI (A14-11M):
          DSP_LIBRARY_PATH: dsp
          CDSP_ARCH: v73
    '';
  };

  # Skels are searched in ADSP_LIBRARY_PATH (+ the compiled-in defaults).
  # Prepend your own skel dir, e.g. QNN's hexagon-v73/unsigned, when needed.
  environment.variables.ADSP_LIBRARY_PATH = dspDir;

  systemd.services.cdsprpcd = {
    description = "CDSP FastRPC listener daemon (root PD)";
    after = [ "dev-fastrpc\\x2dcdsp\\x2dsecure.device" ];
    wantedBy = lib.optional cdsprpcdAtBoot "multi-user.target";
    environment.ADSP_LIBRARY_PATH = dspDir;
    unitConfig = {
      ConditionPathExists = [ "|/dev/fastrpc-cdsp" "|/dev/fastrpc-cdsp-secure" ];
      # Upstream restarts forever; cap it so a broken DSP doesn't spam the log.
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    serviceConfig = {
      Type = "exec";
      ExecStart = "${fastrpc}/bin/cdsprpcd";
      Restart = "on-failure";
      RestartSec = 5;
      # AEE_EITEMBUSY: another listener already attached
      RestartPreventExitStatus = 32;
    };
  };
  };
}
