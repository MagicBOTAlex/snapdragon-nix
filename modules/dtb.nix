# Device tree for the Acer Aspire 14 AI, built from the same tree as the kernel.
{ inputs, ... }:
let
  system = "aarch64-linux";
  pkgs = inputs.nixpkgs.legacyPackages.${system};

  dtb = pkgs.stdenvNoCC.mkDerivation {
    name = "acer-aspire-14-ai-dtb";
    src = inputs.x1p42100-nixos.inputs.linux-src;
    patches = [
      (pkgs.runCommand "aspire-dts-only.patch" { nativeBuildInputs = [ pkgs.patchutils ]; } ''
        filterdiff -x '*/Makefile' ${../patches/2512-arm64-dts-qcom-Add-the-Acer-Aspire-14-AI-and-16-AI.patch} > $out
      '')
      ../patches/2513-arm64-dts-qcom-x1p42100-acer-aspire-14-ai-Enable-audio.patch
      ../patches/2514-arm64-dts-qcom-x1p42100-acer-aspire-14-ai-Enable-Iris.patch
      ../patches/2516-arm64-dts-qcom-x1p42100-acer-aspire-14-ai-Enable-the-front-camera.patch
    ];
    postPatch = ''
      cat ${../dts/aspire14-cpu-thermal.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-camera.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-ec.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-ramoops.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-dmic.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-battery.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-lid-nowake.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-gic-lpi.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-ir-cam.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-pwrkey-quirk.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
      cat ${../dts/aspire14-qref-supply.dtsi} >> arch/arm64/boot/dts/qcom/x1p42100-acer-aspire-14-ai.dts
    '';
    nativeBuildInputs = [ pkgs.dtc pkgs.buildPackages.stdenv.cc ];
    dontConfigure = true;
    buildPhase = ''
      cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
        -I include -I arch/arm64/boot/dts -I arch/arm64/boot/dts/qcom \
        arch/arm64/boot/dts/qcom/x1p-sleep.dtso -o x1p-sleep.pre.dtso
      dtc -@ -I dts -O dtb -o x1p-sleep.dtbo x1p-sleep.pre.dtso
      for b in x1p42100-acer-aspire-14-ai x1p42100-acer-aspire-16-ai; do
        cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
          -I include -I arch/arm64/boot/dts -I arch/arm64/boot/dts/qcom \
          arch/arm64/boot/dts/qcom/$b.dts -o $b.pre.dts
        dtc -@ -I dts -O dtb -o $b-base.dtb $b.pre.dts
        fdtoverlay -i $b-base.dtb -o $b.dtb x1p-sleep.dtbo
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
