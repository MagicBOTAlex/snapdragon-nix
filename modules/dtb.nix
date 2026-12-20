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
in
{
  flake.packages.${system}.dtb = dtb;
  flake.packages.x86_64-linux.dtb = dtb;
}
