# slbounce (TravMurav/slbounce): EFI runtime driver that hooks
# ExitBootServices() and performs Qualcomm "Secure Launch" with Microsoft's
# signed tcblaunch.exe, then bounces into the vacated EL2.
# Built with the x86_64 -> aarch64 cross gcc (no qemu). Outputs:
#   $out/slbounceaa64.efi  systemd-boot driver name (\EFI\systemd\drivers\*aa64.efi)
#   $out/sltest.efi        EFI-shell test app: `sltest.efi \tcblaunch.exe` draws a green bar in EL2 and hangs
#   $out/dtbhack.efi       upstream helper (unused here)
{ lib, stdenv, buildPackages, fetchFromGitHub, noCacheSweep ? false }:

stdenv.mkDerivation {
  pname = "slbounce" + lib.optionalString noCacheSweep "-nosweep";
  version = "0-unstable-2025-10-26";

  src = fetchFromGitHub {
    owner = "TravMurav";
    repo = "slbounce";
    rev = "c090a8cdafa25e4c99df90f8d6f73f3805d9b397";
    fetchSubmodules = true;
    hash = "sha256-4+6U+o88XA+/Two1lEugTHcBqiw9z4qPue/X0R7/dbw=";
  };

  patches = [
    ./0001-sl_GetMemoryMap-only-record-successful-memory-maps.patch
    ./0002-optional-no-cache-sweep.patch
  ];

  # gnu-efi's Make.defaults runs the host gcc (HOSTCC) to probe the arch.
  depsBuildBuild = [ buildPackages.stdenv.cc ];

  # Upstream symlinks /usr/include/elf.h (not on NixOS, slbounce#6).
  postPatch = ''
    substituteInPlace Makefile \
      --replace-fail 'ln -sf /usr/include/elf.h' 'ln -sf ${buildPackages.glibc.dev}/include/elf.h'
  '';

  makeFlags = [ "CROSS_COMPILE=${stdenv.cc.targetPrefix}" ];
  env.CFLAGS = lib.optionalString noCacheSweep "-DSLBOUNCE_NO_CACHE_SWEEP";
  hardeningDisable = [ "all" ];
  enableParallelBuilding = false;

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp out/slbounce.efi $out/slbounceaa64.efi
    cp out/sltest.efi out/dtbhack.efi $out/
    runHook postInstall
  '';

  meta = {
    description = "Qualcomm Secure-Launch bounce into EL2 (needs tcblaunch.exe from Windows)";
    homepage = "https://github.com/TravMurav/slbounce";
    license = lib.licenses.bsd3;
    platforms = [ "aarch64-linux" ];
  };
}
