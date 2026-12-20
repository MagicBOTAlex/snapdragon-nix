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

  config = lib.mkMerge [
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
