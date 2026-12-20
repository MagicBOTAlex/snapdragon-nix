{
  description = "Linux platform support for the Snapdragon X1P42100 (Acer Aspire 14 AI, Purwa)";

  nixConfig = {
    extra-substituters = [ "https://tokoro.cachix.org" ];
    extra-trusted-public-keys = [
      "tokoro.cachix.org-1:ELJbO4Qp3QtnUmo2TcIKf3bhkF4vzy5OXl2vCOkUK2k="
    ];
  };

  inputs = {
    x1p42100-nixos.url = "github:Tokor0/x1p42100-nixos";
    nixpkgs.follows = "x1p42100-nixos/nixpkgs";

    flake-parts.url = "github:hercules-ci/flake-parts";
    import-tree.url = "github:vic/import-tree";
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } (inputs.import-tree ./modules);
}
