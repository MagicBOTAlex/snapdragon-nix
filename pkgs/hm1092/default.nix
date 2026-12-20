# Out-of-tree build of the Himax HM1092 sensor driver (IR camera) against the
# system kernel's dev output. `kernel` is the kernel package the system
# boots; `stdenv` must target the same arch (the flake passes the
# x86_64 -> aarch64 cross stdenv, matching how the kernel itself is built).
#
# This was kernel patch 2562 ("media: i2c: hm1092: add Himax HM1092 mono NIR
# sensor driver"). Out of tree it needs no kernel rebuild and does not have
# to be rebased on every kernel bump. The module is still called hm1092 and
# matches "himax,hm1092", so udev autoloads it from the DT node
# (dts/aspire14-ir-cam.dtso).
#
# Authors, from the patch header:
#   From: Ramshouriesh R <rshouriesh@xxxxxxxxx>
#   Signed-off-by: Ramshouriesh R <rshouriesh@xxxxxxxxx>
# v5 of Ramshouriesh R's series, carried unchanged except for these local
# (BOTSnap) additions:
#  - probe logs the 16-bit chip ID at register 0x0000 (0x1091/0x1092, the
#    identification value), so a sensor that does not answer is visible in
#    dmesg instead of looking like a successful probe
#  - the DT binding from 1/2 (himax,hm1092.yaml here, documentation only,
#    not built)
#  - an optional IR illuminator: an LED class device referenced by a "leds"
#    phandle is lit at its maximum brightness while the sensor streams
#    (module parameter ir_led, default on; pkgs/leds-lm3644 on this laptop)
#  - HFLIP/VFLIP controls (0x0101 bits 0/1), default no flip, which is
#    upright on this laptop
#  - analogue gain decoded (0x0205 = coarse 2^n in bits 6:4, fine 1+n/16 in
#    bits 3:0); the control is linear in 1/16 steps, 16..1984
#
# It uses the kernel's v4l2-cci helpers (V4L2_CCI_I2C). That symbol has no
# prompt; the kernel config gets it from the in-tree sensors that select it.
#
# Drop this package once the driver, with the local additions, is in the
# kernel.
{ lib, stdenv, kernel }:

stdenv.mkDerivation {
  pname = "hm1092";
  version = "0.1-${kernel.modDirVersion}";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Kbuild ./hm1092.c ];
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
    install -Dm444 hm1092.ko \
      $out/lib/modules/${kernel.modDirVersion}/extra/hm1092.ko
    runHook postInstall
  '';

  meta = {
    description = "Himax HM1092 mono NIR sensor driver (Acer Aspire 14 AI IR camera)";
    license = lib.licenses.gpl2Only;
    platforms = [ "aarch64-linux" ];
  };
}
