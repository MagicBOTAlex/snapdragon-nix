# Out-of-tree kernel modules for this platform.
{ inputs, config, ... }:
let
  system = "aarch64-linux";
  # native on the device, cross from an x86_64 builder (../kernel/build-pkgs.nix)
  pkgs = import ../kernel/build-pkgs.nix { inherit inputs; };
  kernel = config.flake.packages.${system}.kernel;

  acerEc = pkgs.callPackage ../pkgs/acer-aspire-ai-ec { inherit kernel; };
  hidKbd = pkgs.callPackage ../pkgs/hid-acer-aspire-kbd { inherit kernel; };
  battmgr = pkgs.callPackage ../pkgs/qcom-battmgr { inherit kernel; };
  lm3644 = pkgs.callPackage ../pkgs/leds-lm3644 { inherit kernel; };
  rtcCntp = pkgs.callPackage ../pkgs/rtc-cntp { inherit kernel; };
in
{
  flake.packages.${system} = {
    acer-aspire-ai-ec = acerEc;
    hid-acer-aspire-kbd = hidKbd;
    qcom-battmgr = battmgr;
    leds-lm3644 = lm3644;
    rtc-cntp = rtcCntp;
  };
}
