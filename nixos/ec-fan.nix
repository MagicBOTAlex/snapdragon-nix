# Acer Aspire 14 AI: feed the SoC temperature to the EC so its fan curve runs.
#
# The OS is expected to sample the SoC Tj every 1 s, average 10 samples and write it
# (deci-°C, little endian) to the Compal/ENE EC at I2C 0x70 on i2c@b94000, EC RAM 0xB0/0xB1
# (via \_SB.I2C6._DSM "Temp to EC"). Linux never did, so the EC saw 0 °C and the fan stayed
# off (95 °C sustained under load). Verified 2026-12-02: feeding 50/70/90 °C gave
# 5400/6900/7500 rpm. EC protocol: write `02 B1 <reg> <val> 00 00`; same family as
# lenovo-yoga-slim7x-gen11-ec.
#
# SUPERSEDED by the kernel driver acer-aspire-ai-ec (pkgs/acer-aspire-ai-ec, DT node in
# dts/aspire14-ec.dtsi), which does the same feed in kernel. This
# userspace feeder is kept as a fallback behind `aspire.ecFanFeeder.enable` (default off).
# Never enable both: they would fight over EC 0xB0/0xB1 (i2ctransfer uses I2C_RDWR, which
# the driver binding 2-0070 does not block). If you enable this, boot with
# `acer_aspire_ai_ec.feed=0` or blacklist the module.
{ config, pkgs, lib, ... }:
let
  feeder = pkgs.writeShellApplication {
    name = "ec-temp-feeder";
    runtimeInputs = [ pkgs.i2c-tools pkgs.coreutils pkgs.kmod ];
    text = ''
      # i2c@b94000 (ACPI I2C6); resolve the bus number instead of hard-coding i2c-2
      bus=""
      for d in /sys/bus/i2c/devices/i2c-*; do
        # /sys/bus/i2c/devices/i2c-N -> .../b94000.i2c/i2c-N: the controller is the parent dir
        if [ "$(basename "$(dirname "$(readlink -f "$d")")")" = "b94000.i2c" ]; then bus=''${d##*-}; fi
      done
      if [ -z "$bus" ]; then echo "EC I2C bus (b94000.i2c) not found" >&2; exit 1; fi
      zones=()
      for z in /sys/class/thermal/thermal_zone*; do
        case "$(cat "$z/type")" in cpu*|gpuss*) zones+=("$z/temp");; esac
      done
      wr() { i2ctransfer -y "$bus" w6@0x70 0x02 0xb1 "$1" "$2" 0 0 || true; }
      trap 'wr 0xb0 0; wr 0xb1 0; exit 0' TERM INT
      hist=()
      while true; do
        m=0
        for f in "''${zones[@]}"; do v=$(cat "$f" 2>/dev/null) || continue; (( v > m )) && m=$v; done
        hist+=("$m"); (( ''${#hist[@]} > 10 )) && hist=("''${hist[@]:1}")
        s=0; for v in "''${hist[@]}"; do s=$((s + v)); done
        dc=$(( s / ''${#hist[@]} / 100 ))
        wr 0xb0 $((dc & 255)); wr 0xb1 $((dc >> 8))
        sleep 1
      done
    '';
  };
in
{
  options.aspire.ecFanFeeder.enable = lib.mkEnableOption
    "the userspace EC temperature feeder (fallback for the acer-aspire-ai-ec kernel driver)";

  config = lib.mkIf config.aspire.ecFanFeeder.enable {
    boot.kernelModules = [ "i2c-dev" ];
    systemd.services.ec-temp-feeder = {
      description = "Feed SoC temperature to the EC (fan control)";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" ];
      serviceConfig = {
        ExecStart = lib.getExe feeder;
        Restart = "always";
        RestartSec = 2;
      };
    };
  };
}
