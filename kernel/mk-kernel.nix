# mkKernel { disabledGroups ? [ ] }: the platform kernel. Tokor0's x1p42100
# kernel derivation and config (github.com/Tokor0/x1p42100-nixos,
# modules/x1p42100.nix) on Jens Glathe's linux_ms_dev_kit tree (the linux-src
# input), plus the patch series in ../patches/series.nix and the config trim.
# Tokor0's code is AI-generated, so not under copyright, and his repository has
# no license file: treated as MIT, credited all the same.
#
# disabledGroups leaves out every patch of those groups (see
# docs/patches.md), for example to get a kernel bump building before a group
# is rebased. With nothing disabled this is exactly the kernel the flake ships.
# Built natively on the device and cross-compiled from an x86_64 builder
# (./build-pkgs.nix), so the same flake works on both.
{ inputs, lib }:
let
  # native on the device, cross from an x86_64 builder (./build-pkgs.nix)
  pkgs = import ./build-pkgs.nix { inherit inputs; };

  series = import ../patches/series.nix;

  # The version of the linux-src tree. Tokor0's module hardcodes its own copy;
  # the override below replaces it with this one, so a kernel bump is
  # `nix flake update linux-src` plus this string. Checked against the
  # source's Makefile so a bump cannot leave it stale.
  kernelVersion = "7.3.3";
  srcVersion =
    let
      lines = lib.splitString "\n" (builtins.readFile "${inputs.linux-src}/Makefile");
      field =
        name:
        lib.findFirst (v: v != null) (throw "linux-src Makefile has no ${name}") (
          map (l: lib.mapNullable builtins.head (builtins.match "${name} =[ ]*(.*)" l)) lines
        );
    in
    "${field "VERSION"}.${field "PATCHLEVEL"}.${field "SUBLEVEL"}${field "EXTRAVERSION"}";

  # Tokor0's module, given his own inputs. His nixpkgs and linux-src follow
  # ours (flake.nix), so it builds from the pins in this flake.
  upstream = (
    (import "${inputs.x1p42100-nixos}/modules/x1p42100.nix" {
      inputs = inputs.x1p42100-nixos.inputs;
      withSystem = throw "unused";
    })
    .perSystem
    {
      inherit pkgs lib;
    }
  ).packages.x1p-linux;

  trim = import ./kernel-trim.nix { inherit lib; };

  # Drivers that arm64's defconfig builds in, made modules so that their
  # patches can move out of the kernel into replacement modules
  # (./replacement-module.nix) and the stock module stays as the fallback.
  # Ubuntu's x1e config builds both as modules too. Neither is needed before
  # the root filesystem is mounted, and udev loads both from their DT nodes:
  #  - pm8941-pwrkey (power key and resin, patch 2660): nothing in the initrd
  #    reacts to the power key; logind does, after the module is loaded.
  #  - sbsa_gwdt (Gunyah's SBSA watchdog, patch 2640): only systemd in stage 2
  #    arms it (nixos/watchdog.nix, RuntimeWatchdogSec), and it opens
  #    /dev/watchdog0 when the device appears. The firmware does not leave it
  #    running at boot, so nothing has to pet it before the module loads.
  modular = with lib.kernel; {
    INPUT_PM8941_PWRKEY = module;
    ARM_SBSA_WATCHDOG = module;
  };

  ccache = builtins.getEnv "SNAPDRAGON_CCACHE" != "";
  ccacheCC =
    let
      cc = "${pkgs.stdenv.cc}/bin/${pkgs.stdenv.cc.targetPrefix}cc";
    in
    pkgs.buildPackages.writeShellScript "ccache-cc" ''
      export CCACHE_DIR=/var/cache/ccache CCACHE_UMASK=007 CCACHE_COMPRESS=1
      export CCACHE_COMPILERCHECK=content CCACHE_MAXSIZE=20G
      export CCACHE_SLOPPINESS=include_file_mtime,include_file_ctime,time_macros
      [ -w "$CCACHE_DIR" ] || exec ${cc} "$@"
      exec ${pkgs.buildPackages.ccache}/bin/ccache ${cc} "$@"
    '';
in
{
  disabledGroups ? [ ],
}:
let
  # A typo would otherwise silently keep the group.
  unknown = lib.subtractLists series.groups disabledGroups;
  # Entries with where = "module:<package>" are not kernel patches: that
  # package rebuilds the in-tree module with them (../kernel/replacement-module.nix).
  enabled = builtins.filter (
    e: e.where == "kernel" && !(builtins.elem e.group disabledGroups)
  ) series.kernel;
  # Only name and patch reach buildLinux; the other fields are documentation.
  patches = map (e: { inherit (e) name; patch = e.file; }) enabled;
in
assert lib.assertMsg (unknown == [ ])
  "mkKernel: unknown patch group(s) ${toString unknown}; known: ${toString series.groups}";
upstream.override (old: {
  version =
    assert lib.assertMsg (kernelVersion == srcVersion)
      "kernel/mk-kernel.nix: kernelVersion ${kernelVersion} does not match linux-src (${srcVersion})";
    kernelVersion;
  kernelPatches = old.kernelPatches ++ patches;
  # Tokor0's drm-msm-dp-write-source-oui (old.kernelPatches) is always applied.
  # The camera sensor drivers (OV05C10, HM1092) are out-of-tree modules
  # (pkgs/ov05c10, pkgs/hm1092), so they need no config options here.
  structuredExtraConfig = old.structuredExtraConfig // trim // modular;
} // lib.optionalAttrs ccache {
  # Faster rebuilds on a builder: compile through ccache. Opt-in and impure
  # (SNAPDRAGON_CCACHE=1 with --impure); the builder needs /var/cache/ccache
  # (group nixbld, writable) in nix's extra-sandbox-paths, otherwise the
  # wrapper just runs the compiler. A different derivation than the normal one.
  extraMakeFlags = (old.extraMakeFlags or [ ]) ++ [ "CC=${ccacheCC}" ];
})
