# Opt-in EL2 (KVM) boot via slbounce + qebspil.
#
# What this adds:
#  * ESP files (systemd-boot extraFiles, installed at switch-to-configuration
#    boot time, removed again when this is disabled):
#      \EFI\systemd\drivers\slbounceaa64.efi   loaded by systemd-boot at startup
#      \EFI\systemd\drivers\qebspilaa64.efi    loaded by systemd-boot at startup
#      \tcblaunch.exe                          slbounce opens it from the ESP root
#      \firmware\qcom\x1p42100\ACER\A14-11M\{qcadsp8380.mbn,adsp_dtbs.elf,qccdsp8380.mbn,cdsp_dtbs.elf}
#  * specialisation "el2": same kernel/initrd/system, EL2 DTB, extra cmdline.
#    systemd-boot shows it as its own entry per generation.
#
# systemd-boot loads every \EFI\systemd\drivers\*aa64.efi on every boot. Both
# drivers gate themselves on the DTB systemd-boot installs for the chosen entry:
#  * slbounce only does Secure Launch if the installed DT has the Adreno
#    zap-shader "disabled" (only true for the -el2 DTB); otherwise it calls the
#    real ExitBootServices() untouched.
#  * qebspil only starts remoteprocs that carry qcom,broken-reset (only in the
#    -el2 DTB); with the normal DTB it finds nothing and registers no EBS hook.
# So normal entries stay at EL1 under Gunyah with the same kernel/DTB/cmdline.
# Kill switch without rebuilding: delete or rename \tcblaunch.exe on the ESP
# (slbounce then fails to load and does nothing).
{ config, lib, pkgs, ... }:
let
  cfg = config.aspire.el2;
  fwDir = "qcom/x1p42100/ACER/A14-11M";
  dspFw = [ "qcadsp8380.mbn" "adsp_dtbs.elf" "qccdsp8380.mbn" "cdsp_dtbs.elf" ];
  dtbName = "qcom/x1p42100-acer-aspire-14-ai-el2.dtb";
  npuKeepAwake = pkgs.callPackage ../pkgs/npu-keepawake {
    fastrpc = pkgs.callPackage ../pkgs/fastrpc.nix { };
  };
in
{
  options.aspire.el2 = {
    enable = lib.mkEnableOption "the opt-in EL2/KVM boot entry (slbounce + qebspil)";
    dtb = lib.mkOption {
      type = lib.types.package;
      description = "Package with ${dtbName} (the A14 DTB + x1-el2.dtso).";
    };
    slbounce = lib.mkOption {
      type = lib.types.package;
      description = "slbounce build providing slbounceaa64.efi.";
    };
    qebspil = lib.mkOption {
      type = lib.types.package;
      description = "qebspil build providing qebspilaa64.efi.";
    };
    tcblaunch = lib.mkOption {
      type = lib.types.path;
      description = ''
        Microsoft-signed tcblaunch.exe copied from the Windows partition
        (C:\Windows\System32). Proprietary: kept out of git. Newer builds lack
        the error path slbounce relies on; test with sltest.efi first.
      '';
    };
    npuKeepAwake = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          In the el2 specialisation only: run npu-keepawake as a service. It holds
          a CDSP sleep-latency vote from a long-lived unsigned user PD so the CDSP
          stays out of deep power collapse (experiment against the EL2
          sleep_statsi.c:537 "Bad wakeup delta" crash).
          Runtime off switch: systemctl stop npu-keepawake.
        '';
      };
      latencyUs = lib.mkOption {
        type = lib.types.ints.between 10 65535;
        default = 10;
        description = "CDSP sleep-latency vote in microseconds.";
      };
    };
    dspFirmware = lib.mkOption {
      type = lib.types.package;
      description = "Package with lib/firmware/${fwDir}/ (the Windows DSP blobs) for qebspil.";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.loader.systemd-boot.extraFiles = {
      "EFI/systemd/drivers/slbounceaa64.efi" = "${cfg.slbounce}/slbounceaa64.efi";
      "EFI/systemd/drivers/qebspilaa64.efi" = "${cfg.qebspil}/qebspilaa64.efi";
      "tcblaunch.exe" = cfg.tcblaunch;
      # Pre-flight test app (EFI shell: `sltest.efi \tcblaunch.exe`): switches
      # to EL2, draws a green bar on top of the screen and hangs on purpose.
      # Not loaded automatically.
      "EFI/el2/sltest.efi" = "${cfg.slbounce}/sltest.efi";
    } // lib.listToAttrs (map (f: {
      name = "firmware/${fwDir}/${f}";
      value = "${cfg.dspFirmware}/lib/firmware/${fwDir}/${f}";
    }) dspFw);

    # Extra systemd-boot menu entry "EFI Shell" (edk2), only to run sltest.efi
    # before the first EL2 boot. Not the default, does nothing unless picked.
    boot.loader.systemd-boot.edk2-uefi-shell.enable = true;

    specialisation.el2.configuration = {
      system.nixos.tags = [ "el2" ];
      hardware.deviceTree = {
        dtbSource = lib.mkForce cfg.dtb;
        name = lib.mkForce dtbName;
        filter = lib.mkForce "x1p42100-acer-aspire-14-ai-el2.dtb";
      };
      # Oryon/x1p42100: without it starting a VM resets the machine
      # (TravMurav/slbounce#10, Surface Pro 12 notes).
      boot.kernelParams = [ "id_aa64mmfr0.ecv=1" ];

      # The -el2 DTB enables the real APSS watchdog (qcom_wdt) instead of
      # Gunyah's SBSA one. If slbounce did NOT switch (driver missing, tcblaunch
      # rejected) this DTB would be running at EL1 and the APSS WDT belongs to
      # Gunyah, so never autoload qcom_wdt; load it only once /dev/kvm proves
      # EL2. systemd's RuntimeWatchdogSec (watchdog.nix) opens /dev/watchdog0
      # lazily, so it picks the device up when it appears.
      boot.blacklistedKernelModules = [ "qcom_wdt" ];

      systemd.services.npu-keepawake = lib.mkIf cfg.npuKeepAwake.enable {
        description = "Hold a CDSP sleep-latency vote (EL2 NPU workaround)";
        wantedBy = [ "multi-user.target" ];
        after = [ "dev-fastrpc\\x2dcdsp.device" ];
        wants = [ "dev-fastrpc\\x2dcdsp.device" ];
        environment.ADSP_LIBRARY_PATH = "/etc/qcom/dsp/cdsp";
        serviceConfig = {
          Type = "exec";
          ExecStart = "${npuKeepAwake}/bin/npu-keepawake -l ${toString cfg.npuKeepAwake.latencyUs}";
          User = "root";
          SupplementaryGroups = [ "fastrpc" ];
          # A crashed CDSP can't be restarted at EL2; don't loop.
          Restart = "no";
        };
      };
      systemd.services.el2-apss-watchdog = {
        description = "Load qcom_wdt (APSS watchdog) when running at EL2";
        wantedBy = [ "sysinit.target" ];
        after = [ "systemd-modules-load.service" ];
        unitConfig = {
          DefaultDependencies = false;
          ConditionPathExists = "/dev/kvm";
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.kmod}/bin/modprobe qcom_wdt";
        };
      };
    };
  };
}
