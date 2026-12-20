# Qualcomm FastRPC userspace (BSD-3-Clause): libadsprpc/libcdsprpc/libsdsprpc,
# the {a,c,s,g}dsprpcd listener daemons, fastrpc_test (+ its prebuilt
# calculator/hap_example/multithreading stubs and v68/v75 Hexagon skels) and
# fastrpc-healthcheck. Not in nixpkgs. Talks to the upstream /dev/fastrpc-* uAPI.
{
  lib,
  stdenv,
  fetchFromGitHub,
  autoreconfHook,
  pkg-config,
  libyaml,
  libbsd,
  patchelf,
  # Where the libraries look for DSP-side files (fastrpc_shell_*, skels) by
  # default. Upstream hardcodes /usr/lib/{rfsa/adsp,dsp}, which don't exist
  # on NixOS; npu.nix fills /etc/qcom/dsp/<subsystem>/.
  configBaseDir ? "/etc/qcom",
  dspSearchPaths ? [ "/etc/qcom/dsp" "/usr/lib/rfsa/adsp" "/usr/lib/dsp" ],
  # fastrpc-healthcheck reads <base>/<remoteproc firmware name> to compare the
  # firmware build ID with the shell's. Upstream: /lib/firmware/, which NixOS
  # doesn't have (and its firmware is .zst-compressed), so npu.nix places an
  # uncompressed copy of the CDSP image here.
  healthcheckFirmwareBase ? "/etc/qcom/firmware/",
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "fastrpc";
  version = "1.0.10";

  src = fetchFromGitHub {
    owner = "qualcomm";
    repo = "fastrpc";
    tag = "v${finalAttrs.version}";
    hash = "sha256-jW8AwGBOcBpFfNKdDCoQG54sJUVGhL1j41xtklP8xj8=";
  };

  nativeBuildInputs = [ autoreconfHook pkg-config patchelf ];
  buildInputs = [ libyaml libbsd ];

  # Upstream form is ";/usr/lib/rfsa/adsp;/usr/lib/dsp;" (leading empty entry
  # = current directory). Each dir is tried as <dir>/<subsystem>/<name> and
  # then <dir>/<name>; the shell is ONLY looked up here (not in
  # ADSP_LIBRARY_PATH), so this has to point at the DSP-side files.
  postPatch = ''
    substituteInPlace src/Makefile.am \
      --replace-fail "-DDEFAULT_DSP_SEARCH_PATHS='\";/usr/lib/rfsa/adsp;/usr/lib/dsp;\"'" \
                     "-DDEFAULT_DSP_SEARCH_PATHS='\";${lib.concatStringsSep ";" dspSearchPaths};\"'"
    substituteInPlace test/fastrpc_healthcheck.c \
      --replace-fail '#define FW_BASE_PATH "/lib/firmware/"' '#define FW_BASE_PATH "${healthcheckFirmwareBase}"'
  '';

  configureFlags = [
    "--with-config-base-dir=${configBaseDir}"
    "--with-systemdsystemunitdir=${placeholder "out"}/lib/systemd/system"
    "--with-udevrulesdir=${placeholder "out"}/lib/udev/rules.d"
    "--with-sysusersdir=${placeholder "out"}/lib/sysusers.d"
  ];

  enableParallelBuilding = true;

  # - The daemons dlopen("lib?dsp_default_listener.so.1") by bare name and the
  #   prebuilt test stubs (lib/fastrpc_test/*.so) have DT_NEEDED
  #   libcdsprpc.so.1 without a RUNPATH; patchelf's shrink-rpath would drop an
  #   rpath that isn't backed by DT_NEEDED, so add it after fixup.
  # - The prebuilt v68/v75 *_skel.so are Hexagon ELF: leave them alone
  #   (patchelf's shrink pass prints "no section headers" for them and skips).
  # - sbin/ has already been moved to bin/ by the time postFixup runs.
  postFixup = ''
    for f in $out/bin/*rpcd $out/bin/fastrpc_test $out/bin/fastrpc-healthcheck; do
      patchelf --add-rpath $out/lib "$f"
    done
    for f in $out/lib/fastrpc_test/*.so; do
      patchelf --set-rpath $out/lib "$f"
    done
  '';

  # The Hexagon skels under share/fastrpc_test are not host ELF.
  stripExclude = [ "share/fastrpc_test/*" ];

  meta = {
    description = "Qualcomm FastRPC userspace library and daemons (DSP offload)";
    homepage = "https://github.com/qualcomm/fastrpc";
    license = lib.licenses.bsd3;
    platforms = [ "aarch64-linux" ];
  };
})
