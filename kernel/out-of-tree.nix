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
  leds-lm3644 = pkgs.callPackage ../pkgs/leds-lm3644 { inherit kernel; };
  rtc-cntp = pkgs.callPackage ../pkgs/rtc-cntp { inherit kernel; };
  ov05c10 = pkgs.callPackage ../pkgs/ov05c10 { inherit kernel; };
  hm1092 = pkgs.callPackage ../pkgs/hm1092 { inherit kernel; };
}
