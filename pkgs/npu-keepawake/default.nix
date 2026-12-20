# npu-keepawake: holds a CDSP sleep-latency vote from a long-lived unsigned
# user PD (via the DSP-side libbenchmark_skel.so from Acer's CDSP package), so
# the CDSP stays out of deep power collapse. EL2 workaround experiment for the
# sleep_statsi.c:537 "Bad wakeup delta" crash, see notes/el2-npu-2.md.
{ lib, stdenv, fastrpc }:

stdenv.mkDerivation {
  pname = "npu-keepawake";
  version = "0.1";

  src = ./npu-keepawake.c;
  dontUnpack = true;

  buildInputs = [ fastrpc ];

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -Wextra -Werror -I${fastrpc}/include -I${fastrpc}/include/fastrpc \
      -o npu-keepawake $src -L${fastrpc}/lib -lcdsprpc -Wl,-rpath,${fastrpc}/lib
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 npu-keepawake $out/bin/npu-keepawake
    runHook postInstall
  '';

  meta = {
    description = "Keep the Snapdragon X CDSP out of deep power collapse (sleep-latency vote)";
    license = lib.licenses.mit;
    platforms = [ "aarch64-linux" ];
    mainProgram = "npu-keepawake";
  };
}
