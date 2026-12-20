# EXPERIMENT: HDMI lane order.
#
# HDMI is DP2 -> QMP combo PHY fdf000 (DP-only) -> DP-to-HDMI bridge. The PHY
# endpoint carries data-lanes = <3 2 1 0> (reversed orientation), copied from
# the Asus Zenbook A14; ACPI does not describe the Acer's wiring. If the Acer
# routes the lanes the other way, AUX still works (EDID read, laptop "sees"
# the monitor) but link training on the main lanes fails, so the monitor gets
# no signal.
#
# This adds a boot entry "hdmi-lanes-normal" with the same system and
# data-lanes = <0 1 2 3>. Pick it in the boot menu, plug HDMI, and run
# lab/tools/laptop/hdmicap.sh.
{ lib, config, ... }:
{
  options.aspire.hdmiLaneTest.enable = lib.mkEnableOption
    "the hdmi-lanes-normal specialisation (HDMI PHY lane order experiment)";

  config = lib.mkIf config.aspire.hdmiLaneTest.enable {
    specialisation.hdmi-lanes-normal.configuration = {
      system.nixos.tags = [ "hdmi-lanes-normal" ];
      hardware.deviceTree.overlays = [
        {
          name = "hdmi-lanes-normal";
          dtsText = ''
            /dts-v1/;
            /plugin/;
            / {
              compatible = "acer,aspire-a14-11m";
            };
            &{/soc@0/phy@fdf000/ports/port@0/endpoint@0} {
              data-lanes = <0 1 2 3>;
            };
          '';
        }
      ];
    };
  };
}
