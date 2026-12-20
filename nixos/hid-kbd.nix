# Acer Aspire 14 AI: mic-mute key and LEDs on the EC keyboard.
#
# The kernel module hid-acer-aspire-kbd (pkgs/hid-acer-aspire-kbd, added to
# boot.extraModulePackages in flake.nix) binds HID 1025:174B, sends KEY_MICMUTE for
# the EC's raw `08 08` report and registers two LEDs:
#   platform::micmute  (output report 8,    default trigger audio-micmute)
#   platform::airplane (output report 0x0F, default trigger rfkill-none = airplane mode)
#
# audio-micmute only fires for ALSA controls tagged as mic-LED controls (snd-ctl-led).
# This ASoC card has no capture switch (UCM sets no CaptureSwitch for the DMICs), so
# PipeWire mutes the source in software and the kernel trigger never sees it. The small
# user service below mirrors the default source's mute state into the LED instead, so
# the LED follows KDE's mic mute from any source (key, tray, apps).
{ config, pkgs, lib, ... }:
let
  cfg = config.aspire.micmuteLed;
  led = "/sys/class/leds/platform::micmute";
  micmuteLedSync = pkgs.writeShellApplication {
    name = "micmute-led-sync";
    runtimeInputs = [ pkgs.pulseaudio pkgs.coreutils ];
    text = ''
      export LC_ALL=C
      last=""
      sync_led() {
        local v=0
        case "$(pactl get-source-mute @DEFAULT_SOURCE@ 2>/dev/null)" in
          *yes*) v=1 ;;
        esac
        if [ "$v" != "$last" ] && echo "$v" > "${led}/brightness"; then
          last=$v
        fi
      }
      sync_led
      # Source changes (mute) and server changes (new default source).
      pactl subscribe | while read -r line; do
        case "$line" in
          *" on source "*|*" on server "*) sync_led ;;
        esac
      done
    '';
  };
in
{
  options.aspire.micmuteLed.sync = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Mirror the PipeWire default source mute into the platform::micmute LED.";
  };

  config = lib.mkIf cfg.sync {
    # Let the (single) desktop user drive the mic LED. The airplane LED needs no
    # helper: its rfkill-none trigger runs in the kernel.
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="leds", KERNEL=="platform::micmute", RUN+="${pkgs.coreutils}/bin/chgrp users /sys%p/brightness", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys%p/brightness"
    '';

    systemd.user.services.micmute-led-sync = {
      description = "Mirror the default source mute into the mic-mute LED";
      wantedBy = [ "default.target" ];
      wants = [ "pipewire-pulse.service" ];
      after = [ "pipewire-pulse.service" ];
      unitConfig.ConditionPathExists = "${led}/brightness";
      serviceConfig = {
        ExecStart = lib.getExe micmuteLedSync;
        Restart = "always";
        RestartSec = 3;
      };
    };
  };
}
