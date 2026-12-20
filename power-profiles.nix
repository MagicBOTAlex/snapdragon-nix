# Power profiles (power-saver / balanced / performance) for KDE's battery applet,
# notes/power-profiles.md.
#
# power-profiles-daemon has no driver for this machine (scmi-cpufreq: no
# intel/amd pstate, no platform_profile; the EC fan modes do nothing), so it only
# offers a do-nothing "placeholder". TuneD's tuned-ppd serves the same D-Bus API
# (net.hadess.PowerProfiles + org.freedesktop.UPower.PowerProfiles) that
# PowerDevil/the applet use, and maps each PPD profile, separately for AC and
# battery, to a TuneD profile that we write here with plain sysfs settings.
#
# Only the sysfs plug-in is used: the cpu plug-in would open /dev/cpu_dma_latency
# (PM QoS) and we don't want anything to touch the C4/CL4 idle states. Governor
# stays schedutil in every profile. The cpufreq boost flag has its own freq QoS
# request in the kernel (policy->boost_freq_req), so it doesn't interact with
# scaling_max_freq; TuneD restores every value it wrote when a profile is
# unapplied (profile switch, service stop).
#
# Each profile also picks the EC driver's fan curve: power-saver
# -> quiet, performance -> cool, balanced -> default (identity, as on Windows).
# The driver keeps fed >= measured from 80 C on whatever the curve says.
{ pkgs, lib, ... }:

let
  cpufreq = "/sys/devices/system/cpu/cpufreq";
  gpuMax = "/sys/class/devfreq/3d00000.gpu/max_freq";
  fanCurve = "/sys/module/acer_aspire_ai_ec/parameters/fan_curve";

  # Every profile sets every knob, so the state never depends on switch order.
  mkProfile =
    {
      summary,
      boost,
      maxFreq0,
      maxFreq4,
      gpuMaxHz,
      rateLimitUs,
      fanCurvePreset ? "default",
    }:
    {
      main.summary = summary;
      sysfs = {
        "${cpufreq}/boost" = boost;
        "${cpufreq}/policy0/scaling_max_freq" = maxFreq0;
        "${cpufreq}/policy4/scaling_max_freq" = maxFreq4;
        "${cpufreq}/policy*/schedutil/rate_limit_us" = rateLimitUs;
        ${gpuMax} = gpuMaxHz;
        ${fanCurve} = fanCurvePreset;
      };
    };
in
{
  services.tuned = {
    enable = true; # also forces services.power-profiles-daemon.enable = false (Plasma enables it)
    ppdSupport = true;
    ppdSettings = {
      main.default = "balanced";
      main.battery_detection = true; # upower OnBattery -> [battery] map below
      profiles = {
        power-saver = "aspire-powersave";
        balanced = "aspire-balanced";
        performance = "aspire-performance";
      };
      battery = {
        balanced = "aspire-balanced-battery";
      };
    };

    profiles = {
      # Windows "Best power efficiency" (BetterBattery): MaxPerformance 74 %
      # (2.19 GHz), boost off. Plus a GPU cap and a slower schedutil ramp.
      aspire-powersave = mkProfile {
        summary = "Aspire 14 AI: CPU max 2.19 GHz, GPU max 666 MHz, no boost";
        boost = 0;
        maxFreq0 = 2188800;
        maxFreq4 = 2188800;
        gpuMaxHz = 666000000;
        rateLimitUs = 2000;
        fanCurvePreset = "quiet";
      };
      # Kernel defaults (what the laptop ran before this module).
      aspire-balanced = mkProfile {
        summary = "Aspire 14 AI: schedutil, full OPP range, no boost";
        boost = 0;
        maxFreq0 = 2956800;
        maxFreq4 = 2956800;
        gpuMaxHz = 1107000000;
        rateLimitUs = 45;
      };
      # Balanced on battery: drop the top OPP (2.96 GHz, least efficient step).
      aspire-balanced-battery = mkProfile {
        summary = "Aspire 14 AI (battery): CPU max 2.61 GHz, no boost";
        boost = 0;
        maxFreq0 = 2611200;
        maxFreq4 = 2611200;
        gpuMaxHz = 1107000000;
        rateLimitUs = 45;
      };
      # Windows enables boost on AC; cluster 1 (policy4) gets 2.976 GHz.
      # policy0 has no boost OPP. Fan works (EC driver), passive trip at 84 °C.
      aspire-performance = mkProfile {
        summary = "Aspire 14 AI: boost on (cluster 1 up to 2.976 GHz), no caps";
        boost = 1;
        maxFreq0 = 2956800;
        maxFreq4 = 2976000;
        gpuMaxHz = 1107000000;
        rateLimitUs = 45;
        fanCurvePreset = "cool";
      };
    };
  };

  # `powerprofilesctl` (talks to tuned-ppd over D-Bus). Only the CLI: installing
  # the whole package would also link its D-Bus/polkit files.
  environment.systemPackages = [
    (pkgs.writeShellScriptBin "powerprofilesctl" ''
      exec ${pkgs.power-profiles-daemon}/bin/powerprofilesctl "$@"
    '')
  ];
}
