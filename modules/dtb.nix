# Device tree for the Acer Aspire 14 AI, built from the same tree as the kernel.
{ inputs, ... }:
let
  system = "aarch64-linux";
  pkgs = inputs.nixpkgs.legacyPackages.${system};
  inherit (pkgs) lib;

  # Acer Aspire 14 AI add-ons in dts/, applied in this order (later ones win
  # where two touch the same property).
  aspire14Overlays = [
    "aspire14-cpu-thermal"
    "aspire14-camera"
    "aspire14-ec"
    "aspire14-ramoops"
    "aspire14-dmic"
    "aspire14-battery"
    "aspire14-gic-lpi"
    "aspire14-ir-cam"
    "aspire14-pwrkey-quirk"
    "aspire14-qref-supply"
  ];

  aspire14Dtbos = lib.concatMapStringsSep " " (o: "${o}.dtbo") aspire14Overlays;

  dtb = pkgs.stdenvNoCC.mkDerivation {
    name = "acer-aspire-14-ai-dtb";
    src = inputs.linux-src;
    patches = [
      (pkgs.runCommand "aspire-dts-only.patch" { nativeBuildInputs = [ pkgs.patchutils ]; } ''
        filterdiff -x '*/Makefile' ${../patches/2512-arm64-dts-qcom-Add-the-Acer-Aspire-14-AI-and-16-AI.patch} > $out
      '')
      ../patches/2513-arm64-dts-qcom-x1p42100-acer-aspire-14-ai-Enable-audio.patch
      ../patches/2514-arm64-dts-qcom-x1p42100-acer-aspire-14-ai-Enable-Iris.patch
      ../patches/2516-arm64-dts-qcom-x1p42100-acer-aspire-14-ai-Enable-the-front-camera.patch
    ];
    # Fragments that need what an overlay cannot do are appended to the board
    # DTS before it is compiled. Only one is left: lid-nowake removes two
    # properties, and an overlay can add or change properties but not delete
    # them (/delete-property/ has no overlay encoding).
    postPatch = ''
      cat ${../dts/aspire14-lid-nowake.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
    '';
    nativeBuildInputs = [ pkgs.dtc pkgs.buildPackages.stdenv.cc ];
    dontConfigure = true;
    # Every other add-on is a real overlay (dts/*.dtso), so the board DTS stays
    # the board patches' output and each add-on survives a kernel bump on its
    # own. They are applied with fdtoverlay in the order of aspire14Overlays,
    # the order the fragments used to be appended in, and x1p-sleep comes last
    # as before. Overlays are compiled with -@ so their labels (ir_led,
    # gic_lpi_tables, ...) stay in __symbols__ for later overlays.
    buildPhase = ''
      dtcpp() {
        cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
          -I include -I arch/arm64/boot/dts -I arch/arm64/boot/dts/qcom \
          "$1" -o "$2"
      }
      dtcpp arch/arm64/boot/dts/qcom/x1p-sleep.dtso x1p-sleep.pre.dtso
      dtc -@ -I dts -O dtb -o x1p-sleep.dtbo x1p-sleep.pre.dtso
    ''
    + lib.concatMapStrings (o: ''
      dtcpp ${../dts + "/${o}.dtso"} ${o}.pre.dtso
      dtc -@ -I dts -O dtb -o ${o}.dtbo ${o}.pre.dtso
    '') aspire14Overlays
    + ''
      for b in x1p42100-acer-aspire-14-ai x1p42100-acer-aspire-16-ai; do
        dtcpp arch/arm64/boot/dts/qcom/$b.dts $b.pre.dts
        dtc -@ -I dts -O dtb -o $b-base.dtb $b.pre.dts
        if [ $b = x1p42100-acer-aspire-14-ai ]; then extra="${aspire14Dtbos}"; else extra=; fi
        fdtoverlay -i $b-base.dtb -o $b.dtb $extra x1p-sleep.dtbo
        rm $b-base.dtb
      done
    '';
    installPhase = ''
      mkdir -p $out/qcom
      cp *.dtb $out/qcom/
    '';
  };

  # EL2 variant for the opt-in el2 boot entry (nixos/el2.nix): the A14 DTB plus
  # the kernel's x1-el2.dtso (Linux owns the PCIe SMMU, ITS and APSS watchdog;
  # zap shader off, which is also slbounce's switch gate) and x1-el2-sleep.dtso.
  # The sleep overlay makes the system-wide sleep state (DRIPS) a
  # system-suspend-only state and adds SS1 for runtime idle. Upstream: without
  # it "it hangs the SoC after the first s2idle".
  # The first EL2 boots (2026-12-03) did not apply it and the CDSP died on
  # sleep_statsi.c:537 ("Bad interrupt latency delta") after idle.
  #
  # qcom,broken-reset (set by x1-el2.dtso) is deleted: kernel patch 2661 makes
  # qcom_q6v5_pas use full PAS at EL2 on x1p42100, and the driver refuses to
  # probe when both are set. PAS means Linux loads and starts the ADSP/CDSP
  # itself (AOSS load_state, XO/aggre2 clocks, restart after a crash) instead of
  # attaching to the qebspil-started DSPs; qebspil only starts nodes that still
  # carry qcom,broken-reset, so it now leaves them alone. These two must stay in
  # step: without the patch the DSPs would not probe at all.
  dtbEl2 = pkgs.stdenvNoCC.mkDerivation {
    name = "acer-aspire-14-ai-dtb-el2";
    src = inputs.linux-src;
    nativeBuildInputs = [ pkgs.dtc pkgs.buildPackages.stdenv.cc ];
    dontConfigure = true;
    buildPhase = ''
      q=arch/arm64/boot/dts/qcom
      for o in x1-el2 x1-el2-sleep; do
        cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
          -I include -I arch/arm64/boot/dts -I $q $q/$o.dtso -o $o.pre.dtso
        dtc -@ -I dts -O dtb -o $o.dtbo $o.pre.dtso
      done
      fdtoverlay -i ${dtb}/qcom/x1p42100-acer-aspire-14-ai.dtb \
        -o x1p42100-acer-aspire-14-ai-el2.dtb x1-el2.dtbo x1-el2-sleep.dtbo
      d=x1p42100-acer-aspire-14-ai-el2.dtb
      # Final EL2 state: ADSP attach-only, CDSP disabled.  The NPU at EL2 is
      # deferred (see docs/el2.md): attach-only
      # loses the boot-completion race in sleep_statsi.c:537, PAS cannot
      # re-establish the firmware-only QDSP6SS clock, the MMIO reset does not
      # change the EL2 wake latency, and the LPR registry is unreachable.
      # Disabling the node keeps qebspil from starting the CDSP and keeps
      # /dev/fastrpc-cdsp absent.
      fdtput -t x $d / qcom,el2-attach-only 1
      fdtput -t x $d /soc@0/remoteproc@6800000 qcom,broken-reset 1
      fdtput -t s $d /soc@0/remoteproc@32300000 status disabled
      fdtput -t x $d /soc@0/rsc@17500000/power-controller qcom,keep-uefi-corners 1
      [ "$(fdtget $d /soc@0/gpu@3d00000/zap-shader status)" = disabled ]
      [ "$(fdtget $d /soc@0/watchdog@1c840000 status)" = disabled ]
      [ "$(fdtget $d /soc@0/watchdog@17410000 status)" = okay ]
      [ "$(fdtget $d /soc@0/iommu@15400000 status)" = okay ]
      fdtget $d /soc@0/remoteproc@6800000 qcom,broken-reset > /dev/null
      [ "$(fdtget $d /soc@0/remoteproc@32300000 status)" = disabled ]
      fdtget $d / qcom,el2-attach-only > /dev/null
      fdtget $d /soc@0/rsc@17500000/power-controller qcom,keep-uefi-corners > /dev/null
      fdtget $d /cpus/domain-idle-states/domain-sleep-1 arm,psci-suspend-param > /dev/null
    '';
    installPhase = ''
      mkdir -p $out/qcom
      cp x1p42100-acer-aspire-14-ai-el2.dtb x1-el2.dtbo x1-el2-sleep.dtbo $out/qcom/
    '';
  };
in
{
  flake.packages.${system} = { inherit dtb; dtb-el2 = dtbEl2; };
  flake.packages.x86_64-linux = { inherit dtb; dtb-el2 = dtbEl2; };
}
