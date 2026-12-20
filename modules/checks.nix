# Flake checks: everything this flake builds itself, so one command shows
# whether a kernel, nixpkgs or patch change still builds. They are the same
# derivations as the packages (and the system), so building the checks fills
# the store with exactly what a deploy needs.
#
# The kernel and the out-of-tree modules are cross-compiled when evaluated
# with --impure on x86_64 (../kernel/build-pkgs.nix); the device tree and the
# patched programs are aarch64 builds either way (on x86_64 through binfmt or
# the binary cache). The x86_64 set is the aarch64 set, as with the packages:
#   nix flake check --impure
#   nix build --impure .#checks.x86_64-linux.kernel
# lab/tools/update check builds them all and prints a summary.
{ config, lib, ... }:
let
  system = "aarch64-linux";
  packages = config.flake.packages.${system};
  names = [
    # kernel and device tree (modules/kernel.nix, modules/dtb.nix)
    "kernel"
    "dtb"
    # out-of-tree kernel modules (modules/otm.nix)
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
    # patched userspace programs (modules/userspace.nix)
    "btop"
    "ffmpeg-iris"
    "libcamera-mono"
    "v4l2-relayd"
    "llama-cpp-oryon"
  ];
  checks = lib.genAttrs names (n: packages.${n});
in
{
  flake.checks.${system} = checks;
  flake.checks.x86_64-linux = checks;
}
