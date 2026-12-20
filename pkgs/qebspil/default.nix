# qebspil (stephan-gh/qebspil): EFI boot-services driver that starts the
# ADSP/CDSP from UEFI (via TZ PAS, still at EL1) late in ExitBootServices(),
# so Linux at EL2 can *attach* to them (qcom,broken-reset). Only remoteprocs
# with qcom,broken-reset in the installed DT are started (default build), so
# it is inert for the normal EL1 DTB. Firmware is read from the ESP at
# \firmware\<firmware-name>.
#
# Local patch: tell AOSS over QMP that the ADSP/CDSP image
# runs ("load_state" off, then on) right before auth_and_reset, the way Linux
# qcom_q6v5_prepare() does before a PAS start at EL1. Without it AOSS only
# hears "on" from Linux at attach time, after the DSP has booted.
{ lib, stdenv, buildPackages, fetchFromGitHub }:

stdenv.mkDerivation {
  pname = "qebspil";
  version = "0-unstable-2025-10-20";

  src = fetchFromGitHub {
    owner = "stephan-gh";
    repo = "qebspil";
    rev = "8e4d9e676a3b3afe136cda9b953a2139ff1a32d0";
    fetchSubmodules = true;
    hash = "sha256-kWUXzeYWNxGgmjt/p9yozrWc5ouUs0XXBRfiFMlu+QQ=";
  };

  patches = [
    # justririll/x1e-sleep qebspil/0001 (4e84b60, GPL-2.0-only like qebspil),
    # also carried by n1c0la84/book4-edge-linux install/el2/. Same AOSS QMP
    # (0x0c300000) and IPCC (0x00408000) addresses on x1p42100 (hamoa.dtsi).
    ./0001-pil-send-AOSS-load_state-off-on-before-starting-ADSP.patch
    # Start remoteprocs tagged qcom,qebspil-start even without
    # qcom,broken-reset.  The EL2 CDSP uses this so qebspil performs the
    # Gunyah/TZ clock and rail bring-up, while Linux still starts it via PAS
    # later (qcom,broken-reset deliberately absent).
    ./0002-dtb-also-start-qcom-qebspil-start-rprocs.patch
  ];

  depsBuildBuild = [ buildPackages.stdenv.cc ];
  makeFlags = [ "CROSS_COMPILE=${stdenv.cc.targetPrefix}" ];
  hardeningDisable = [ "all" ];
  enableParallelBuilding = false;

  installPhase = ''
    runHook preInstall
    install -Dm644 out/qebspilaa64.efi $out/qebspilaa64.efi
    runHook postInstall
  '';

  meta = {
    description = "Start Qualcomm remoteprocs from UEFI before ExitBootServices";
    homepage = "https://github.com/stephan-gh/qebspil";
    license = lib.licenses.gpl2Only;
    platforms = [ "aarch64-linux" ];
  };
}
