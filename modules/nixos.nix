# The platform as a NixOS module: kernel, device tree, out-of-tree modules and
# the hardware features in ../nixos/*.nix. Host personalisation (users, hostname,
# desktop) belongs in the downstream configuration, not here.
{ config, inputs, lib, ... }:
let
  system = "aarch64-linux";
  flakeConfig = config;
  kernel = config.flake.packages.${system}.kernel;
  dtb = config.flake.packages.${system}.dtb;
  moduleNames = [
    "acer-aspire-ai-ec"
    "hid-acer-aspire-kbd"
    "qcom-battmgr"
    "aux-bridge"
    "qcom-iris"
    "qcom-cpucp-mbox"
    "pm8941-pwrkey"
    "sbsa-gwdt"
    "qcom-camss"
    "qcom-audio"
    "msm"
    "leds-lm3644"
    "rtc-cntp"
    "rtc-tad"
    "ov05c10"
    "hm1092"
  ];
  extraModules = map (n: config.flake.packages.${system}.${n}) moduleNames;
in
{
  flake.nixosModules.aspire14 =
    { config, lib, pkgs, ... }:
    let
      disabled = config.snapdragon.kernel.disabledPatchGroups;
      # With nothing disabled these are the flake's own kernel and modules, the
      # very same derivations. Otherwise the kernel is rebuilt without those
      # groups and the out-of-tree modules are rebuilt against it.
      kernel' =
        if disabled == [ ] then kernel else flakeConfig.flake.lib.mkKernel { disabledGroups = disabled; };
      modules' =
        if disabled == [ ] then
          extraModules
        else
          let
            built = import ../kernel/out-of-tree.nix {
              pkgs = import ../kernel/build-pkgs.nix { inherit inputs; };
              kernel = kernel';
              disabledGroups = disabled;
            };
            # A replacement module (kernel/replacement-module.nix) whose
            # patches are all in disabled groups installs nothing by itself,
            # so the stock in-tree driver is used; it needs no entry here.
            # The camera sensor drivers are of no use without the CAMSS
            # support of the camera group, so they go with it.
            dropped = lib.optionals (builtins.elem "camera" disabled) [ "ov05c10" "hm1092" ];
          in
          map (n: built.${n}) (lib.subtractLists dropped moduleNames);
    in
    {
      imports = [
        inputs.x1p42100-nixos.modules.nixos.x1p
        ../nixos/firmware-option.nix
        ../nixos/aspire14.nix
      ];

      options.snapdragon.kernel.disabledPatchGroups = lib.mkOption {
        type = lib.types.listOf (lib.types.enum (import ../patches/series.nix).groups);
        default = [ ];
        example = [ "experimental" ];
        description = ''
          Kernel patch groups (patches/series.nix, docs/patches.md) to leave
          out, for a kernel bump that breaks a group: disable it, build, then
          rebase the group. The features of a disabled group stop working.
          Any non-empty value rebuilds the kernel and the out-of-tree modules.
        '';
      };

      config = {
        hardware.deviceTree.dtbSource = dtb;
        aspire.el2.dtb = lib.mkDefault flakeConfig.flake.packages.${system}.dtb-el2;
        boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor kernel');
        boot.extraModulePackages = modules';
        warnings = lib.optional (disabled != [ ])
          "snapdragon.kernel.disabledPatchGroups: the kernel is built without ${lib.concatStringsSep ", " disabled}; docs/patches.md lists what stops working.";
      };
    };
}
