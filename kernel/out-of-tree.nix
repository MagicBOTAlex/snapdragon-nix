# The out-of-tree kernel modules of this platform, built against `kernel`.
# modules/otm.nix builds them for the flake's kernel; the NixOS module builds
# them again when snapdragon.kernel.disabledPatchGroups gives a different one.
# disabledGroups also reaches the replacement modules (../kernel/replacement-module.nix),
# which leave out their series.nix patches of those groups.
{ pkgs, kernel, disabledGroups ? [ ] }:
{
  acer-aspire-ai-ec = pkgs.callPackage ../pkgs/acer-aspire-ai-ec { inherit kernel; };
  hid-acer-aspire-kbd = pkgs.callPackage ../pkgs/hid-acer-aspire-kbd { inherit kernel; };
  qcom-battmgr = pkgs.callPackage ../pkgs/qcom-battmgr { inherit kernel disabledGroups; };
  # More replacement modules: in-tree drivers with patches/series.nix entries
  # marked where = "module:<name>".
  aux-bridge = pkgs.callPackage ../pkgs/aux-bridge { inherit kernel disabledGroups; };
  qcom-iris = pkgs.callPackage ../pkgs/qcom-iris { inherit kernel disabledGroups; };
  qcom-cpucp-mbox = pkgs.callPackage ../pkgs/qcom-cpucp-mbox { inherit kernel disabledGroups; };
  pm8941-pwrkey = pkgs.callPackage ../pkgs/pm8941-pwrkey { inherit kernel disabledGroups; };
  sbsa-gwdt = pkgs.callPackage ../pkgs/sbsa-gwdt { inherit kernel disabledGroups; };
  qcom-camss = pkgs.callPackage ../pkgs/qcom-camss { inherit kernel disabledGroups; };
  qcom-audio = pkgs.callPackage ../pkgs/qcom-audio { inherit kernel disabledGroups; };
  msm = pkgs.callPackage ../pkgs/msm { inherit kernel disabledGroups; };
  leds-lm3644 = pkgs.callPackage ../pkgs/leds-lm3644 { inherit kernel; };
  rtc-cntp = pkgs.callPackage ../pkgs/rtc-cntp { inherit kernel; };
  rtc-tad = pkgs.callPackage ../pkgs/rtc-tad { inherit kernel; };
  ov05c10 = pkgs.callPackage ../pkgs/ov05c10 { inherit kernel; };
  hm1092 = pkgs.callPackage ../pkgs/hm1092 { inherit kernel; };
}
