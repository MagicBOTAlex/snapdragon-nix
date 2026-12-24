# Noise-suppressed microphone.
#
# Linux stand-in for Windows' "AI Noise Reduction / AI Echo Cancellation" (Fluence NN on
# the ADSP, which can't run here). A virtual source "Microphone (noise suppressed)" becomes
# the default source:
#
#   raw mic (alsa_input...HiFi__Mic__source, DMIC0 + DMIC1 + DMIC3, 3 ch)
#     -> [echoCancel] PipeWire echo-cancel, WebRTC AEC + HPF, mono; echo reference = the
#        monitor of "Speakers (protected)" (what we send to the speakers)
#     -> sum to mono (+6 dB, roughly Windows' +8 dB DSP pre-gain)
#     -> 100 Hz 2nd-order high-pass
#     -> DeepFilterNet 3 (LADSPA, 48 kHz) or RNNoise
#
# The raw mic stays available ("Internal microphones (raw)"), just not the default. All
# streams are passive: nothing runs, and the mic stays closed, until an app records from
# the virtual source. Measured on botsnap (2026-12-03): DeepFilterNet
# ~38 % of one core while recording, RNNoise ~13 %, echo-cancel ~4-8 %.
#
# Loaded by the PipeWire daemon (not WirePlumber's software-dsp like speaker-protect.nix):
# the raw mic must stay visible, so there is no hide-parent to gain. The LADSPA plugins
# are given by absolute store path, so neither services.pipewire.extraLadspaPackages nor
# the WirePlumber LADSPA_PATH matters here.
{ config, lib, pkgs, ... }:
let
  cfg = config.aspire.mic;
  rawMic = "alsa_input.platform-sound.HiFi__Mic__source";
  protectedSink = "speaker_protect_in"; # speaker-protect.nix
  ecSource = "aspire_mic_ec_source";

  denoisers = {
    deepfilternet = {
      node = {
        type = "ladspa";
        name = "ns";
        plugin = "${pkgs.deepfilternet}/lib/ladspa/libdeep_filter_ladspa.so";
        label = "deep_filter_mono";
        # 100 = unlimited. 30 dB took the quiet floor from -39.5 to -66 dBFS with speech
        # unchanged.
        control = { "Attenuation Limit (dB)" = cfg.attenuationLimit; };
      };
      input = "ns:Audio In";
      output = "ns:Audio Out";
    };
    rnnoise = {
      node = {
        type = "ladspa";
        name = "ns";
        plugin = "${pkgs.rnnoise-plugin}/lib/ladspa/librnnoise_ladspa.so";
        label = "noise_suppressor_mono";
        control = { "VAD Threshold (%)" = 50.0; };
      };
      input = "ns:Input";
      output = "ns:Output";
    };
  };
  ns = denoisers.${cfg.denoiser};

  # With echo-cancel in front, the capture is already mono: PipeWire downmixes FL+FR to
  # MONO as (FL+FR)/2, so Gain 2.0 gives the same +6 dB as summing the two channels.
  mixer =
    if cfg.echoCancel then
      { type = "builtin"; name = "mix"; label = "mixer"; control = { "Gain 1" = 2.0; }; }
    else
      { type = "builtin"; name = "mix"; label = "mixer"; control = { "Gain 1" = 1.0; "Gain 2" = 1.0; }; };

  echoCancelModule = {
    name = "libpipewire-module-echo-cancel";
    args = {
      "library.name" = "aec/libspa-aec-webrtc";
      # The reference is a stream capturing the monitor of the protected sink (instead of an
      # extra "echo-cancel sink" that apps would have to play into).
      "monitor.mode" = true;
      "audio.rate" = 48000;
      "audio.channels" = 1;
      "audio.position" = [ "MONO" ];
      "capture.props" = {
        "node.name" = "aspire_mic_ec_capture";
        "target.object" = rawMic;
        "node.passive" = true;
      };
      "sink.props" = {
        "node.name" = "aspire_mic_ec_reference";
        "target.object" = protectedSink;
        "node.passive" = true;
      };
      "source.props" = {
        "node.name" = ecSource;
        "node.description" = "Microphone (echo-cancelled only)";
        # Below the raw mic (1696) and the noise-suppressed source: never the default.
        "priority.session" = 100;
        "priority.driver" = 100;
      };
      # DeepFilterNet/RNNoise do the noise suppression; WebRTC AGC would pump the noise floor.
      "aec.args" = {
        "webrtc.high_pass_filter" = true;
        "webrtc.noise_suppression" = false;
        "webrtc.gain_control" = false;
      };
    };
  };

  nsModule = {
    name = "libpipewire-module-filter-chain";
    args = {
      "node.description" = "Microphone (noise suppressed)";
      "media.name" = "Microphone (noise suppressed)";
      "audio.rate" = 48000;
      "filter.graph" = {
        nodes = [
          mixer
          { type = "builtin"; name = "hp"; label = "bq_highpass"; control = { "Freq" = 100.0; "Q" = 0.7071; }; }
          ns.node
        ];
        links = [
          { output = "mix:Out"; input = "hp:In"; }
          { output = "hp:Out"; input = ns.input; }
        ];
        inputs = if cfg.echoCancel then [ "mix:In 1" ] else [ "mix:In 1" "mix:In 2" ];
        outputs = [ ns.output ];
      };
      "capture.props" = {
        "node.name" = "aspire_mic_ns_capture";
        "target.object" = if cfg.echoCancel then ecSource else rawMic;
        "node.passive" = true;
        "stream.dont-remix" = true;
      } // (if cfg.echoCancel then {
        "audio.channels" = 1;
        "audio.position" = [ "MONO" ];
      } else {
        "audio.channels" = 2;
        "audio.position" = [ "FL" "FR" ];
      });
      "playback.props" = {
        "node.name" = "aspire_mic_ns_source";
        "media.class" = "Audio/Source";
        "audio.channels" = 1;
        "audio.position" = [ "MONO" ];
        # Above the raw mic (1696): WirePlumber picks it as the default source unless the
        # user chose another one.
        "priority.session" = 2100;
        "priority.driver" = 2100;
      };
    };
  };
in
{
  options.aspire.mic = {
    noiseSuppression = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Add the \"Microphone (noise suppressed)\" virtual source and make it the default.";
    };
    denoiser = lib.mkOption {
      type = lib.types.enum [ "deepfilternet" "rnnoise" ];
      default = "deepfilternet";
      description = ''
        deepfilternet: DeepFilterNet 3, best quality, ~38 % of one core while recording.
        rnnoise: lighter (~13 %), gates harder between words.
      '';
    };
    attenuationLimit = lib.mkOption {
      type = lib.types.float;
      default = 30.0;
      description = "DeepFilterNet attenuation limit in dB (100 = unlimited; 12-24 = gentler).";
    };
    echoCancel = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Put WebRTC echo cancellation (reference: Speakers (protected)) in front of the noise suppressor.";
    };
  };

  config = lib.mkIf cfg.noiseSuppression {
    services.pipewire.extraConfig.pipewire."61-aspire-mic-ns" = {
      "context.modules" = lib.optional cfg.echoCancel echoCancelModule ++ [ nsModule ];
    };

    # Name the raw mic so it's clear in KDE which one is unprocessed.
    services.pipewire.wireplumber.extraConfig."53-aspire-mic-raw" = {
      "monitor.alsa.rules" = [{
        matches = [{ "node.name" = rawMic; }];
        actions.update-props = {
          "node.description" = "Internal microphones (raw)";
          # ALSA has no channel map for the 3-channel VA capture, so PipeWire
          # would expose AUX0/AUX1/AUX2 and drop the third channel on remix.
          "audio.position" = [ "FL" "FR" "FC" ];
        };
      }];
    };
  };
}
