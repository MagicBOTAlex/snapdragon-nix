# npu-profile: real CDSP/NPU utilization via the DSP-side sysmonquery skel.
#
# The kernel exposes no NPU load counter; the numbers come from the sysmon
# service inside the CDSP firmware, queried over FastRPC from a user PD with
# Acer's libsysmonquery_skel.so (installed by npu.nix in /etc/qcom/dsp/cdsp).
# See pkgs/npu-profile/npu-profile.c.
{ lib, stdenv, fastrpc }:

stdenv.mkDerivation {
  pname = "npu-profile";
  version = "0.1";

  src = ./npu-profile.c;
  dontUnpack = true;

  buildInputs = [ fastrpc ];

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -Wextra -Werror -I${fastrpc}/include \
      -o npu-profile $src -L${fastrpc}/lib -lcdsprpc -Wl,-rpath,${fastrpc}/lib
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 npu-profile $out/bin/npu-profile
    runHook postInstall
  '';

  meta = {
    description = "Sample Qualcomm Hexagon NPU (CDSP) Q6/HVX/HMX utilization and clock over FastRPC";
    license = lib.licenses.bsd3;
    platforms = [ "aarch64-linux" ];
    mainProgram = "npu-profile";
  };
}
