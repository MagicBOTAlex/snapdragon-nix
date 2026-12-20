# Lab-only: build pmicpoke.ko against a given kernel dev output (the one the
# laptop is running), cross from the desktop. Not part of any system.
#   nix build --impure -f lab/tools/laptop/pmicpoke/build.nix \
#     --argstr kdev /nix/store/...-linux-...-7.3.3-dev
{ kdev, flake ? builtins.getFlake "path:${toString ../../../..}" }:
let
  pkgs = import ../../../../kernel/build-pkgs.nix { inputs = flake.inputs; };
  kernel = flake.packages.aarch64-linux.kernel;
  inherit (pkgs) lib stdenv;
in
stdenv.mkDerivation {
  pname = "pmicpoke";
  version = kernel.modDirVersion;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Kbuild ./pmicpoke.c ];
  };
  nativeBuildInputs = kernel.moduleBuildDependencies;
  hardeningDisable = [ "pic" "format" ];
  makeFlags = [
    "-C" "${builtins.storePath kdev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)"
    "ARCH=${stdenv.hostPlatform.linuxArch}"
  ] ++ lib.optional (stdenv.hostPlatform != stdenv.buildPlatform)
    "CROSS_COMPILE=${stdenv.cc.targetPrefix}";
  buildFlags = [ "modules" ];
  preBuild = ''makeFlagsArray+=("KCFLAGS=-Werror -Wno-missing-include-dirs")'';
  installPhase = "install -Dm444 pmicpoke.ko $out/pmicpoke.ko";
}
