# Out-of-tree build of the TI LM3644 torch LED driver (IR illuminator)
# against the system kernel's dev output. `kernel` is the kernel package the
# system boots; `stdenv` must target the same arch (the flake passes the
# x86_64 -> aarch64 cross stdenv, matching how the kernel itself is built).
{ lib, stdenv, kernel }:

stdenv.mkDerivation {
  pname = "leds-lm3644";
  version = "0.1-${kernel.modDirVersion}";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Kbuild ./leds-lm3644.c ];
  };

  nativeBuildInputs = kernel.moduleBuildDependencies;
  hardeningDisable = [ "pic" "format" ];

  makeFlags = [
    "-C" "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)"
    "ARCH=${stdenv.hostPlatform.linuxArch}"
    "W=1"
  ] ++ lib.optional (stdenv.hostPlatform != stdenv.buildPlatform)
    "CROSS_COMPILE=${stdenv.cc.targetPrefix}";

  buildFlags = [ "modules" ];

  # Warnings are errors. The jglathe tree adds -I ubuntu/include, which the
  # dev output lacks; W=1 flags that directory, not anything in this driver.
  preBuild = ''
    makeFlagsArray+=("KCFLAGS=-Werror -Wno-missing-include-dirs")
  '';

  installPhase = ''
    runHook preInstall
    install -Dm444 leds-lm3644.ko \
      $out/lib/modules/${kernel.modDirVersion}/extra/leds-lm3644.ko
    runHook postInstall
  '';

  meta = {
    description = "TI LM3644 torch LED driver (Acer Aspire 14 AI IR illuminator)";
    license = lib.licenses.gpl2Only;
    platforms = [ "aarch64-linux" ];
  };
}
