# Battery charge limit.
#
# qcom_battmgr exposes the ADSP firmware charge limit as
# charge_control_{start,end}_threshold on qcom-battmgr-bat (start 50-95 or 0,
# end 55-100; end 100 = no limit). KDE's battery settings write these files
# directly; upower only offers its "limit charging" switch when the udev
# property CHARGE_LIMIT is set.
{ config, lib, pkgs, ... }:
let
  cfg = config.aspire.battery;
  bat = "/sys/class/power_supply/qcom-battmgr-bat";
in
{
  options.aspire.battery.chargeLimit = lib.mkOption {
    type = lib.types.nullOr (lib.types.ints.between 55 100);
    default = null;
    example = 80;
    description = ''
      Charge limit (percent) written to charge_control_end_threshold at boot.
      The firmware stops charging there and resumes 5 % below it. null leaves
      the thresholds alone (whatever the firmware, upower or KDE set).
    '';
  };

  options.aspire.battery.lazyWriteback = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      On battery, flush dirty pages every 15 s and let them age up to 60 s
      (vm.dirty_writeback_centisecs 1500, dirty_expire_centisecs 6000) instead
      of the kernel's 5 s / 30 s. Idle NVMe writes halve (2.0 -> 1.0 MB/min,
      34 -> 26 write IOs/min, measured with the screen off). A kernel crash on
      battery can lose up to ~60 s of unsynced writes. On AC the defaults return.
    '';
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.lazyWriteback {
      systemd.services.writeback-power = {
        description = "Writeback interval for AC / battery";
        wantedBy = [ "multi-user.target" ];
        serviceConfig.Type = "oneshot";
        # The power supplies send a burst of change events while they register
        # at boot; every one restarts this unit, so no start rate limit.
        unitConfig.StartLimitIntervalSec = 0;
        script = ''
          ac=0
          for p in /sys/class/power_supply/*; do
            case "$(cat $p/type 2>/dev/null)" in
              Mains|USB) [ "$(cat $p/online 2>/dev/null)" = 1 ] && ac=1 ;;
            esac
          done
          if [ $ac = 1 ]; then wb=500 ex=3000; else wb=1500 ex=6000; fi
          echo $wb > /proc/sys/vm/dirty_writeback_centisecs
          echo $ex > /proc/sys/vm/dirty_expire_centisecs
          echo "ac=$ac: dirty_writeback ''${wb} cs, dirty_expire ''${ex} cs"
        '';
      };
      # Charger plug/unplug (USB-C PD shows up as the USB psy, a barrel as Mains).
      services.udev.extraRules = ''
        SUBSYSTEM=="power_supply", ACTION=="change", ATTR{type}=="Mains|USB", RUN+="${pkgs.systemd}/bin/systemctl --no-block restart writeback-power.service"
      '';
    })

    {
      # upower (1.91.x) reads CHARGE_LIMIT="start,end" from udev, the same format
      # as its 60-upower-battery.hwdb. That only works with the qcom_battmgr
      # override from flake.nix (pkgs/qcom-battmgr, patches/2572): the stock
      # driver reports model_name as "\aAP22ABN~~~..." (padded Pascal string),
      # systemd-udevd refuses the control character and drops *every* uevent of
      # the battery, so it never gets a udev db entry and no rule or hwdb match
      # applies. The rule below is kept as a
      # belt-and-braces match that reads no attributes.
      services.udev.extraRules = ''
        SUBSYSTEM=="power_supply", KERNEL=="qcom-battmgr-bat", ENV{CHARGE_LIMIT}="75,80"
      '';

      # The pmic-glink node now references the SDAM charge-limit cells
      # (dts/aspire14-battery.dtsi). pmic_glink can probe in the initrd (via
      # pmic_glink_altmode), and fw_devlink makes it wait for its nvmem
      # supplier, so ship the SDAM driver in the initrd too.
      boot.initrd.availableKernelModules = [ "nvmem_qcom_spmi_sdam" ];
    }

    (lib.mkIf (cfg.chargeLimit != null) {
      systemd.services.battery-charge-limit = {
        description = "Set the battery charge limit to ${toString cfg.chargeLimit} %";
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-modules-load.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        # The battery service on the ADSP comes up some seconds after the
        # psy is registered; until then writes fail with EAGAIN. Retry ~60 s.
        script = ''
          f=${bat}/charge_control_end_threshold
          for i in $(seq 60); do
            if [ -w "$f" ] && echo ${toString cfg.chargeLimit} > "$f" 2>/dev/null; then
              echo "charge limit: start $(cat ${bat}/charge_control_start_threshold), end $(cat "$f")"
              exit 0
            fi
            sleep 1
          done
          echo "could not set $f" >&2
          exit 1
        '';
      };
    })
  ];
}
