# The platform as a NixOS module: kernel, device tree, out-of-tree modules and
# the hardware features in ../nixos/*.nix. Host personalisation (users, hostname,
# desktop) belongs in the downstream configuration, not here.
{ config, inputs, lib, ... }:
let
  system = "aarch64-linux";
  kernel = config.flake.packages.${system}.kernel;
  dtb = config.flake.packages.${system}.dtb;
  extraModules = [
    config.flake.packages.${system}.acer-aspire-ai-ec
    config.flake.packages.${system}.hid-acer-aspire-kbd
    config.flake.packages.${system}.qcom-battmgr
    config.flake.packages.${system}.leds-lm3644
    config.flake.packages.${system}.rtc-cntp
  ];
in
{
  flake.nixosModules.aspire14 =
    { lib, pkgs, ... }:
    {
      imports = [
        inputs.x1p42100-nixos.modules.nixos.x1p
        ../nixos/firmware-option.nix
        ../nixos/aspire14.nix
      ];

      hardware.deviceTree.dtbSource = dtb;
      boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor kernel);
      boot.extraModulePackages = extraModules;
    };
}
