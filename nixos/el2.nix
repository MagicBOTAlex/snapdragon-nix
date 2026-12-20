# EL2 (KVM) boot via slbounce + qebspil, next to the EL1 (Gunyah) boot.
#
#   aspire.el2.enable = true;    # EL1 main entry + an "el2" entry
#   aspire.el2.default = true;   # EL2 main entry + an "el1" fallback entry
#
# What this adds:
#  * ESP files (systemd-boot extraFiles, installed at switch-to-configuration
#    boot time, removed again when this is disabled):
#      \EFI\systemd\drivers\slbounceaa64.efi   loaded by systemd-boot at startup
#      \EFI\systemd\drivers\qebspilaa64.efi    loaded by systemd-boot at startup
#      \tcblaunch.exe                          slbounce opens it from the ESP root
#      \firmware\qcom\x1p42100\ACER\A14-11M\{qcadsp8380.mbn,adsp_dtbs.elf,qccdsp8380.mbn,cdsp_dtbs.elf}
#  * the EL2 system: same kernel/initrd, EL2 DTB, extra cmdline, the APSS
#    watchdog, no NPU. With `default` it is the main entry and a
#    specialisation "el1" is the plain system; without it the main entry is
#    the plain system and a specialisation "el2" is the EL2 one. systemd-boot
#    shows both entries for every generation.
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
  npuKeepAwake = pkgs.callPackage ../pkgs/npu-keepawake { };
in
{
  options.aspire.el2 = {
    enable = lib.mkEnableOption "EL2/KVM boot (slbounce + qebspil): an EL2 entry next to the EL1 one";
    default = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Which entry is the main one. false: every generation boots at EL1
        (under Gunyah) and has an extra "el2" entry. true: every generation
        boots at EL2 and has an extra "el1" entry as the fallback.
        The main entry is what systemd-boot boots by default, so a
        hibernation image always resumes through the kernel that wrote it.
        Do not pin an entry with `bootctl set-default`: that EFI variable
        overrides loader.conf and keeps an old generation as the default.
      '';
    };
    active = lib.mkOption {
      type = lib.types.bool;
      default = cfg.default;
      defaultText = lib.literalExpression "config.aspire.el2.default";
      internal = true;
      description = "Whether this system (main entry or specialisation) is the EL2 one.";
    };
    dtb = lib.mkOption {
      type = lib.types.package;
      description = "Package with ${dtbName} (the A14 DTB + x1-el2.dtso + x1-el2-sleep.dtso; the flake's dtb-el2 by default).";
    };
    slbounce = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/slbounce { };
      defaultText = lib.literalExpression "pkgs.callPackage ../pkgs/slbounce { }";
      description = "slbounce build providing slbounceaa64.efi.";
    };
    qebspil = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/qebspil { };
      defaultText = lib.literalExpression "pkgs.callPackage ../pkgs/qebspil { }";
      description = "qebspil build providing qebspilaa64.efi.";
    };
    tcblaunch = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default =
        let fw = config.snapdragon.firmware.path; in
        if fw != null && builtins.pathExists (fw + "/el2/tcblaunch.exe") then fw + "/el2/tcblaunch.exe" else null;
      defaultText = lib.literalExpression "snapdragon.firmware.path + \"/el2/tcblaunch.exe\" if it exists";
      description = ''
        Microsoft-signed tcblaunch.exe copied from the Windows partition
        (C:\Windows\System32). Proprietary: kept out of git. Newer builds lack
        the error path slbounce relies on; test with sltest.efi first.
        10.0.26100.3476 (this laptop's) works.
      '';
    };
    npuKeepAwake = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          In the el2 specialisation only: run npu-keepawake as a service. It
          pings the static CDSP utilities handle every 16 ms so the CDSP stays
          out of deep power collapse without holding a user PD (experiment
          against the EL2 sleep_statsi.c:537 "Bad interrupt latency delta"
          crash; off by default since the EL2 DTB carries x1-el2-sleep, the
          suspected real cause).
          Runtime off switch: systemctl stop npu-keepawake.
        '';
      };
      latencyUs = lib.mkOption {
        type = lib.types.ints.between 10 65535;
        default = 10;
        description = "CDSP sleep-latency vote in microseconds.";
      };
      busyMs = lib.mkOption {
        type = lib.types.ints.between 0 1000;
        default = 0;
        description = ''
          Ping the CDSP every N ms (one invoke on the static DSP utilities
          handle; no user PD, no HVX). 0 falls back to the 16 ms default.
        '';
      };
    };
    dspFirmware = lib.mkOption {
      type = lib.types.package;
      description = "Package with lib/firmware/${fwDir}/ (the Windows DSP blobs) for qebspil.";
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [ {
    assertions = [{
      assertion = cfg.tcblaunch != null;
      message = "aspire.el2.enable needs aspire.el2.tcblaunch (or <snapdragon.firmware.path>/el2/tcblaunch.exe).";
    }];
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

    # The other entry. Specialisations inherit this configuration and only
    # flip `active`.
    specialisation = if cfg.default then {
      el1.configuration = {
        system.nixos.tags = [ "el1" ];
        aspire.el2.active = lib.mkForce false;
      };
    } else {
      el2.configuration = {
        system.nixos.tags = [ "el2" ];
        aspire.el2.active = lib.mkForce true;
      };
    };
  }

  # Everything that makes a system the EL2 one.
  (lib.mkIf cfg.active {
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
        # sysinit, not multi-user: the CDSP can crash ~1.8 s after attach, so
        # the vote has to be in before sysinit.target completes.  Drop the
        # default service dependencies (which would order us *after*
        # sysinit.target) and order us before the target instead, so this
        # binary is already spinning on /dev/fastrpc-cdsp while the CDSP is
        # still probing and pings it on the first open that can succeed.
        wantedBy = [ "sysinit.target" ];
        before = [ "sysinit.target" ];
        unitConfig.DefaultDependencies = false;
        environment.ADSP_LIBRARY_PATH = "/etc/qcom/dsp/cdsp";
        serviceConfig = {
          Type = "exec";
          ExecStart = "${npuKeepAwake}/bin/npu-keepawake -l ${toString cfg.npuKeepAwake.latencyUs}"
            + lib.optionalString (cfg.npuKeepAwake.busyMs > 0)
                " -b ${toString cfg.npuKeepAwake.busyMs}";
          User = "root";
          SupplementaryGroups = [ "fastrpc" ];
          # Keep the ping alive across transient FastRPC errors; a dead CDSP
          # makes the unit fail its first invoke and systemd retries.
          Restart = "always";
          RestartSec = 1;
        };
      };
      # The NPU profile service (npu-profile) is pulled into multi-user.target
      # and Wants/After=dev-fastrpc-cdsp.device.  The CDSP is disabled in this
      # system, so the device never appears: the start job waits and
      # holds multi-user/graphical targets, so SDDM runs but Plasma never
      # starts (seen on gen 172, 2026-12-07).  Disable it here; EL1 keeps the
      # working NPU profile.
      systemd.services.npu-load.enable = false;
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
  })
  ]);
}
