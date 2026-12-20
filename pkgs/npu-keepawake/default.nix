# npu-keepawake: pings the static DSP utilities handle (FastRPC handle 2,
# method 0) every 16 ms so the CDSP never sees an idle window long enough for
# the LPR solver to enter deep power collapse. It creates no user PD and holds
# no HVX/DCVS/clock vote, so other FastRPC clients are unaffected (verified on
# EL1: 2000 pings + 3 concurrent fastrpc_test sessions all pass). EL2
# workaround for the sleep_statsi.c:537 "Bad interrupt latency delta" crash.
{ lib, stdenv }:

stdenv.mkDerivation {
  pname = "npu-keepawake";
  version = "0.4";

  src = ./npu-keepawake.c;
  dontUnpack = true;

  buildPhase = ''
    runHook preBuild
    $CC -O2 -Wall -Wextra -Werror -o npu-keepawake $src
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 npu-keepawake $out/bin/npu-keepawake
    runHook postInstall
  '';

  meta = {
    description = "Keep the Snapdragon X CDSP out of deep power collapse (stateless utilities ping)";
    license = lib.licenses.mit;
    platforms = [ "aarch64-linux" ];
    mainProgram = "npu-keepawake";
  };
}
