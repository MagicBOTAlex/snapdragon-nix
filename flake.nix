{
  description = "Linux platform support for the Snapdragon X1P42100 (Acer Aspire 14 AI, Purwa)";

  nixConfig = {
    extra-substituters = [ "https://tokoro.cachix.org" ];
    extra-trusted-public-keys = [
      "tokoro.cachix.org-1:ELJbO4Qp3QtnUmo2TcIKf3bhkF4vzy5OXl2vCOkUK2k="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Kernel source: Jens Glathe's (jglathe) linux_ms_dev_kit tree, the
    # Ubuntu-based Snapdragon X kernel. A kernel bump is a new tag here plus
    # kernelVersion in kernel/mk-kernel.nix.
    linux-src = {
      url = "github:jglathe/linux_ms_dev_kit?ref=refs/tags/jg/ubuntu-qcom-x1e-7.3.3-jg-5";
      flake = false;
    };

    # Tokor0's X1P42100 flake (github.com/Tokor0/x1p42100-nixos): the kernel
    # derivation and config we build on, and the x1p NixOS module. It follows
    # our nixpkgs and our linux-src, so the pins above decide what it builds.
    x1p42100-nixos = {
      url = "github:Tokor0/x1p42100-nixos";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.linux-src.follows = "linux-src";
    };

    flake-parts.url = "github:hercules-ci/flake-parts";
    import-tree.url = "github:vic/import-tree";
  };

  outputs =
    inputs:
    inputs.flake-parts.lib.mkFlake { inherit inputs; } (inputs.import-tree ./modules);
}
