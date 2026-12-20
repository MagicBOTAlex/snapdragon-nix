# SPDX-License-Identifier: GPL-2.0-only
#
# EXPERIMENT: DSP speaker protection with V/I feedback (boot entry "spk-protect").
# Verified on the Acer 2026-12-05 (lab/notes/dsp-speaker-protection.md): V/I data tracks the
# signal on both amplifiers, the DSP reacts to the coil temperature (test thermal targets), the
# service follows PipeWire stream starts/stops.
#
# Port of x1e-speakers by Kirill Mitrofanov <kmitrqq@gmail.com>
# (https://github.com/justririll/x1e-speakers, commit 83c4f1f, GPL-2.0-only; topology m4
# BSD-3-Clause from linux-msm/audioreach-topology). The V/I feedback service and spkr-temp
# are our copies of its userspace/ scripts (credit headers in speaker-vi/); this module
# follows its nixos/x1e-speakers.nix, hence GPL-2.0-only like those files.
#
# What the "spk-protect" specialisation adds on top of the normal system:
#  - topology with SP (0x070010E2) on the WSA playback graph and SP_VI (0x070010E3) on the
#    WSA V/I feedback (MultiMedia5 capture = hw:0,4), control link SP_VI -> SP. It carries
#    calibration values from the vendor ACDB, so it is never part of this repository: it is
#    taken from the optional vendor tree (snapdragon.firmware.path, like acerFirmware in
#    aspire14.nix) or from aspire.speakerVi.topology. Without it no boot entry is built.
#  - DT overlay: "WSA VI Capture" link (WSA_CODEC_DMA_TX_0 <- wsa884x VI DAIs <- swr0 ports
#    10/11) and per-port block packing for those ports.
#  - spkr-vi-feedback service: keeps the V/I capture running while the speakers play, mutes
#    (WSA RX digital volume 0) when V/I data is missing.
#  - spkr-temp: raw V/I readout / rough coil temperature.
# Unchanged: the high-pass + limiter sink (speaker-protect.nix) and the kernel gain caps
# (WSA RX digital <= 81, PA <= 6). Upstream's "Windows gain" options
# (snd_soc_wsa884x.pa_dre_gain, snd_soc_x1e80100.speaker_protection) are not set here.
#
# Needs the kernel patches of x1e-speakers (kernel/0001-0007 = patches/2661-2667) in the
# common kernel.
{ config, lib, pkgs, ... }:
let
  cfg = config.aspire.speakerVi;
  fwPath = config.snapdragon.firmware.path;

  # Topology: explicit option, else <vendor tree>/speaker-protection/<name>.
  tplgName = "X1E80100-ACER-Aspire-14-AI-tplg.bin";
  tplgSrc =
    if cfg.topology != null then cfg.topology
    else if fwPath != null then fwPath + "/speaker-protection/X1E80100-ACER-Aspire-14-AI-SPVI-tplg.bin"
    else null;
  haveTplg = tplgSrc != null && builtins.pathExists tplgSrc;

  # Installed under the name q6apm requests for our card model, over the Romulus copy of
  # aspire14.nix (hiPrio survives compressFirmware: it keeps meta). The build fails unless the
  # file has the V/I front end where the service expects it: MultiMedia5 capture = PCM 4.
  spTopology = lib.hiPrio (pkgs.runCommand "acer-a14-spvi-topology"
    { nativeBuildInputs = [ pkgs.python3 ]; } ''
      d=$out/lib/firmware/qcom/x1e80100; mkdir -p $d
      cp ${builtins.path { path = tplgSrc; name = "acer-a14-spvi-tplg.bin"; }} $d/${tplgName}
      python3 -I ${./speaker-vi/tplg-pcms.py} $d/${tplgName} > pcms.txt
      cat pcms.txt
      grep -q '^hw:N,1 .* playback=1 .*MultiMedia2 Playback$' pcms.txt
      grep -q '^hw:N,4 .* capture=1 .*MultiMedia5 Capture$' pcms.txt
    '');

  # spkr-temp with the unit constants from aspire.speakerVi.spkrTemp (kept out of the repo).
  spkrTempEnv = lib.concatStringsSep " " (lib.mapAttrsToList (n: v: "${n}=${lib.escapeShellArg v}") cfg.spkrTemp);
  spkrTemp = pkgs.writeShellScriptBin "spkr-temp" ''
    exec env ${spkrTempEnv} ${pkgs.python3}/bin/python3 -I ${./speaker-vi/spkr-temp.py} "$@"
  '';

  # Optional UCM variant (aspire.speakerVi.ucmViRoutes): the V/I routes in the HiFi verb.
  # Built from the parent system's patched UCM (aspire14.nix), referenced through this let
  # binding, so the specialisation's own override does not feed back into it.
  parentUcm = config.environment.sessionVariables.ALSA_CONFIG_UCM2;
  viRoutes = pkgs.writeText "acer-vi-routes" ''
    		cset "name='WSA WSA_AIF_VI Mixer WSA_SPKR_VI_1' 1"
    		cset "name='WSA WSA_AIF_VI Mixer WSA_SPKR_VI_2' 1"
    		cset "name='MultiMedia5 Mixer WSA_CODEC_DMA_TX_0' 1"
  '';
  ucmVi = pkgs.runCommand "alsa-ucm-conf-acer-aspire-ai-vi" { } ''
    mkdir -p $out/share/alsa
    cp -r ${parentUcm} $out/share/alsa/ucm2
    chmod -R u+w $out/share/alsa/ucm2
    q=$out/share/alsa/ucm2/Qualcomm/x1e80100
    a=$q/Acer-Aspire-AI-HiFi.conf
    s=$q/Acer-Aspire-AI-SpeakerSeq.conf
    # VISENSE Switch must stay 0: the VI capture DAI (x1e-speakers kernel/0002) owns the port.
    [ "$(grep -c "VISENSE Switch' 0" $s)" = 4 ]
    ! grep -q "VISENSE Switch' 1" $s
    # Insert after the last verb route, once.
    [ "$(grep -c "cset \"name='MultiMedia4 Mixer VA_CODEC_DMA_TX_0' 1\"" $a)" = 1 ]
    ! grep -q 'WSA_AIF_VI\|MultiMedia5' $a
    sed -i "/cset \"name='MultiMedia4 Mixer VA_CODEC_DMA_TX_0' 1\"/r ${viRoutes}" $a
    [ "$(grep -c "WSA_AIF_VI Mixer WSA_SPKR_VI_[12]' 1\|MultiMedia5 Mixer WSA_CODEC_DMA_TX_0' 1" $a)" = 3 ]
  '';
  ucmViDir = "${ucmVi}/share/alsa/ucm2";

  spConfig = {
    hardware.firmware = [ spTopology ];

    # No filter on purpose: each configuration selects exactly one DTB via
    # hardware.deviceTree.filter (aspire14.nix / el2.nix), and a named filter
    # silently stops matching when the EL2 specialisation renames its DTB
    # (x1p42100-acer-aspire-14-ai-el2.dtb) - that is how this overlay went
    # missing in the EL2 boot entry in Dec 2026 (V/I capture EINVAL forever,
    # spkr-vi-feedback muting + toggling the card profile on every stream).
    hardware.deviceTree.overlays = [{
      name = "acer-a14-wsa-vi";
      dtsFile = ./speaker-vi/x1p42100-acer-aspire-14-ai-wsa-vi.dtso;
    }];

    systemd.services.spkr-vi-feedback = {
      description = "WSA speaker protection V/I feedback";
      wantedBy = lib.mkIf cfg.autoStart [ "multi-user.target" ];
      after = [ "sound.target" "sys-kernel-debug.mount" ];
      # The sound card appears ~11 s after boot; the script exits until then and is
      # restarted every 2 s, which must not hit the default 5-starts-in-10-s limit.
      startLimitIntervalSec = 0;
      path = with pkgs; [ alsa-utils coreutils gnugrep gnused gawk util-linux pulseaudio pipewire systemd ];
      environment = {
        CARD_ID = "X1E80100ACERAsp";
        PCM_DEV = "4";    # MultiMedia5 capture (checked in spTopology)
        SPK_PCM = "1";    # MultiMedia2 = UCM Speaker PlaybackPCM hw:${CardId},1
        WARMUP = if cfg.warmUp then "1" else "0";
        RESTART_PLAYBACK = if cfg.restartPlayback then "1" else "0";
      };
      serviceConfig = {
        # sh (bash in POSIX mode), as upstream runs it.
        ExecStart = "${pkgs.bash}/bin/sh ${./speaker-vi/spkr-vi-feedback.sh}";
        Restart = "always";
        RestartSec = 2;
        StateDirectory = "spkr-vi-feedback";
      };
    };

    environment.systemPackages = [ spkrTemp ];

    environment.sessionVariables.ALSA_CONFIG_UCM2 = lib.mkIf (cfg.ucmViRoutes && !cfg.asDefault) (lib.mkForce ucmViDir);
    systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = lib.mkIf (cfg.ucmViRoutes && !cfg.asDefault) (lib.mkForce ucmViDir);
    systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = lib.mkIf (cfg.ucmViRoutes && !cfg.asDefault) (lib.mkForce ucmViDir);

    # The gain caps stay: refuse upstream's "Windows gain" options in this entry.
    assertions = [{
      assertion = !(lib.hasInfix "pa_dre_gain=1" config.boot.extraModprobeConfig
        || lib.hasInfix "speaker_protection=1" config.boot.extraModprobeConfig);
      message = "spk-protect keeps the kernel speaker gain caps; do not set pa_dre_gain/speaker_protection.";
    }];
  };
in
{
  options.aspire.speakerVi = {
    enable = lib.mkEnableOption "the spk-protect specialisation (DSP speaker protection with V/I feedback)";

    asDefault = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Put the speaker protection into the normal system instead of a separate
        "spk-protect" boot entry. Set it per host: the topology is calibrated per unit.
      '';
    };

    topology = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        SP/SP_VI topology built for this laptop (vendor calibration inside, never commit it).
        The ACDB V/I sense constants must be rescaled to the Linux wsa884x sense gains
        (VSENSE -24 dB / ISENSE 12 dB vs the ACDB's -21 / 6 dB), and R0/T0 should be this
        unit's cold coil resistance; see lab/notes/dsp-speaker-protection.md.
        Default: <snapdragon.firmware.path>/speaker-protection/X1E80100-ACER-Aspire-14-AI-SPVI-tplg.bin.
      '';
    };

    autoStart = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Start spkr-vi-feedback at boot. Without it SP runs without feedback (and nothing
        mutes the speakers when feedback is missing) until `systemctl start spkr-vi-feedback`.
      '';
    };

    warmUp = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Upstream's boot-time warm-up: 1 s of digital silence on the speaker PCM with V/I
        capture (SP RX adds its 40 Hz pilot tone, so the amplifiers do output a little).
      '';
    };

    restartPlayback = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Recovery when V/I stays missing: PipeWire card profile off for 5 s and back (lets the
        SoundWire bus suspend and re-enumerate the amplifiers). Removes and recreates
        "Speakers (protected)" too.
      '';
    };

    ucmViRoutes = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Also set the V/I routes in the UCM HiFi verb (the service sets them anyway).
      '';
    };

    spkrTemp = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = { SPKR_OHM_PER_COUNT = "6.16,6.17"; SPKR_REF = "0.70,0.60"; SPKR_T0 = "25"; };
      description = ''
        Environment for spkr-temp (SPKR_REF, SPKR_OHM_PER_COUNT, SPKR_T0, SPKR_T_MAX, SPKR_VFS).
        Unit/vendor values: set them from the host configuration, not in this repository.
        Empty = raw mode (R, V, I in counts).
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    {
      warnings = lib.optional (!haveTplg)
        "aspire.speakerVi: no SP/SP_VI topology (${toString tplgSrc}); speaker protection with V/I feedback is not built.";
      assertions = [{
        assertion = !(cfg.asDefault && cfg.ucmViRoutes);
        message = "aspire.speakerVi.ucmViRoutes only works in the spk-protect specialisation (asDefault = false).";
      }];
    }
    # In the normal system (asDefault), or as the "spk-protect" boot entry.
    (lib.mkIf (haveTplg && cfg.asDefault) spConfig)
    (lib.mkIf (haveTplg && !cfg.asDefault) {
      specialisation.spk-protect.configuration = spConfig // { system.nixos.tags = [ "spk-protect" ]; };
    })
  ]);
}
