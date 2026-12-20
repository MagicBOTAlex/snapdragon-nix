# qcom_battmgr rebuilt out of tree with patches/2572 (padded Pascal-style
# model_name), without rebuilding the kernel.
#
# The source is the kernel's own qcom_battmgr.c: taken from kernel.src with
# every kernelPatches hunk for that file applied (filterdiff), so it matches
# the in-tree module (2570/2571 included), plus 2572 on top. The .ko goes to
# lib/modules/<ver>/updates/, which depmod prefers over kernel/, so modprobe
# (and the initrd, if it ever ships the module) picks this copy. Drop this
# package once 2572 is in the kernel build.
{ lib, stdenv, kernel, patchutils }:

stdenv.mkDerivation {
  pname = "qcom-battmgr-padded-strings";
  version = "0.1-${kernel.modDirVersion}";

  src = kernel.src;
  sourceRoot = ".";
  unpackPhase = ''
    runHook preUnpack
    if [ -d "$src" ]; then
      cp "$src/drivers/power/supply/qcom_battmgr.c" qcom_battmgr.c
    else
      tar -xf "$src" --wildcards --strip-components=1 '*/drivers/power/supply/qcom_battmgr.c'
      mv drivers/power/supply/qcom_battmgr.c qcom_battmgr.c
    fi
    chmod u+w qcom_battmgr.c
    runHook postUnpack
  '';

  nativeBuildInputs = kernel.moduleBuildDependencies ++ [ patchutils ];
  hardeningDisable = [ "pic" "format" ];

  patchPhase = ''
    runHook prePatch
    mkdir -p tree/drivers/power/supply
    mv qcom_battmgr.c tree/drivers/power/supply/
    for p in ${lib.concatMapStringsSep " " (p: "${p.patch}") kernel.kernelPatches} ${../../patches/2572-power-supply-qcom_battmgr-Handle-padded-Pascal-strings.patch}; do
      filterdiff -i '*/drivers/power/supply/qcom_battmgr.c' "$p" > hunk.patch
      if [ -s hunk.patch ]; then
        echo "applying $p"
        patch -p1 -d tree --forward --no-backup-if-mismatch < hunk.patch
      fi
    done
    # Guard: 2572 must be in (the build would otherwise silently ship the stock driver).
    grep -q 'len && !isprint(src\[0\]) && len < n' tree/drivers/power/supply/qcom_battmgr.c
    mv tree/drivers/power/supply/qcom_battmgr.c .
    echo 'obj-m := qcom_battmgr.o' > Kbuild
    runHook postPatch
  '';

  makeFlags = [
    "-C" "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)"
    "ARCH=${stdenv.hostPlatform.linuxArch}"
  ] ++ lib.optional (stdenv.hostPlatform != stdenv.buildPlatform)
    "CROSS_COMPILE=${stdenv.cc.targetPrefix}";

  buildFlags = [ "modules" ];

  preBuild = ''
    makeFlagsArray+=("KCFLAGS=-Werror -Wno-missing-include-dirs")
  '';

  installPhase = ''
    runHook preInstall
    install -Dm444 qcom_battmgr.ko \
      $out/lib/modules/${kernel.modDirVersion}/updates/qcom_battmgr.ko
    runHook postInstall
  '';

  meta = {
    description = "qcom_battmgr with the padded Pascal-string fix (out-of-tree override)";
    license = lib.licenses.gpl2Only;
    platforms = [ "aarch64-linux" ];
  };
}
