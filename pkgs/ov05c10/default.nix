# Out-of-tree build of the OmniVision OV05C10 sensor driver (front webcam)
# against the system kernel's dev output. `kernel` is the kernel package the
# system boots; `stdenv` must target the same arch (the flake passes the
# x86_64 -> aarch64 cross stdenv, matching how the kernel itself is built).
#
# This was kernel patch 2560 ("media: i2c: Add OV05C10 camera sensor
# driver"). Out of tree it needs no kernel rebuild and does not have to be
# rebased on every kernel bump. The module is still called ov05c10 and
# matches "ovti,ov05c10", so udev autoloads it from the DT node (patch 2516).
#
# Authors, from the patch header:
#   From: Pratap Nirujogi <pratap.nirujogi@amd.com>
#   Co-developed-by: Venkata Narendra Kumar Gutta <vengutta@amd.com>
#   Signed-off-by: Venkata Narendra Kumar Gutta <vengutta@amd.com>
#   Co-developed-by: Bin Du <bin.du@amd.com>
#   Signed-off-by: Bin Du <bin.du@amd.com>
#   Signed-off-by: Pratap Nirujogi <pratap.nirujogi@amd.com>
# AMD's v4 submission,
# https://lore.kernel.org/r/20250714205805.1329403-1-pratap.nirujogi@amd.com,
# adapted locally (BOTSnap) for device tree on the Acer Aspire 14 AI:
#  - of_match_table "ovti,ov05c10" and a DT binding (ovti,ov05c10.yaml here,
#    documentation only, not built)
#  - optional active-low "reset" GPIO (AMD "enable" GPIO kept as fallback)
#  - dovdd/avdd/dvdd supplies (dummy if absent), power on/off sequence reused
#    as runtime PM callbacks
#  - chip ID check at probe (0x4305 at page 0 reg 0x00)
#  - get_selection (crop = native = 2888x1808) for libcamera
#  - HBLANK derived from the 30 fps line time (v4's hts - width was
#    negative), PIXEL_RATE read-only
#  - fixes: VBLANK was never written (inverted error check), cached page
#    desynced after the stream-on table writes the page register,
#    update_pbits skipped the write when already on the right page,
#    state_lock shared with the control handler
#  - HFLIP/VFLIP controls (page 1 reg 0x32), Bayer code follows them;
#    default no flip, which is upright on this laptop
#  - optional power-domains in the binding (MCLK behind a camera GDSC); the
#    I2C core attaches a single domain, runtime PM then gates it
# MCLK stays at 24 MHz: the PLL values in the register table assume it.
#
# It uses the kernel's v4l2-cci helpers (V4L2_CCI_I2C). That symbol has no
# prompt; the kernel config gets it from the in-tree sensors that select it.
#
# Drop this package once the driver, with the DT support, is in the kernel.
{ lib, stdenv, kernel }:

stdenv.mkDerivation {
  pname = "ov05c10";
  version = "0.1-${kernel.modDirVersion}";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./Kbuild ./ov05c10.c ];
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
    install -Dm444 ov05c10.ko \
      $out/lib/modules/${kernel.modDirVersion}/extra/ov05c10.ko
    runHook postInstall
  '';

  meta = {
    description = "OmniVision OV05C10 camera sensor driver (Acer Aspire 14 AI front webcam)";
    license = lib.licenses.gpl2Plus;
    platforms = [ "aarch64-linux" ];
  };
}
