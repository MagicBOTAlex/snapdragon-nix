# Speaker protection stopgap (no DSP speaker protection on Linux yet).
# 150 Hz 4th-order Butterworth high-pass (Acer's DTS tuning treats these drivers as having ~no output
# below ~250 Hz) + -3 dBFS lookahead limiter, as a "Speakers (protected)" sink in front of the raw
# speaker sink; made the preferred default sink. The kernel gain cap (SpkrLeft/Right PA <= 6) stays.
#
# The filter-chain is loaded by WirePlumber's software-dsp hook (not by the pipewire daemon), when the
# raw speaker sink appears, with hide-parent: every client except WirePlumber gets permission "-" on
# the raw sink, so users only see "Speakers (protected)" and can't bypass the limiter. The filter
# also goes away with the raw sink (profile switch), and comes back with it.
#
# Fixed chain under the protected sink (notes/mics.md, "Speaker defaults"):
#   protected sink volume (user) -> HP -> limiter (-3 dBFS) -> raw sink (software volume locked at
#   1.0, hidden from clients) -> WSA RX digital 81 (-3 dB, kernel cap) -> PA 6 (0 dB, kernel cap; set
#   by our UCM, which has no hardware mixer element for the speaker anymore).
# Measured 2026-12-02 (speech clip peaking at -1.9 dBFS, digital level at the raw sink):
#   0.75 / -6 dBFS: peak -9.0, loudest 100 ms -21.4 dBFS
#   1.00 / -6 dBFS: peak -6.0, -14.9
#   1.00 / -3 dBFS: peak -3.0, -13.5
{ pkgs, ... }:
let
  rawSink = "alsa_output.platform-sound.HiFi__Speaker__sink";
  # libpipewire-module-filter-chain arguments.
  filterArgs = {
    "node.description" = "Speakers (protected)";
    "media.name" = "Speakers (protected)";
    "filter.graph" = {
      nodes = [
        { type = "builtin"; name = "hpL1"; label = "bq_highpass"; control = { "Freq" = 150.0; "Q" = 0.5412; }; }
        { type = "builtin"; name = "hpL2"; label = "bq_highpass"; control = { "Freq" = 150.0; "Q" = 1.3066; }; }
        { type = "builtin"; name = "hpR1"; label = "bq_highpass"; control = { "Freq" = 150.0; "Q" = 0.5412; }; }
        { type = "builtin"; name = "hpR2"; label = "bq_highpass"; control = { "Freq" = 150.0; "Q" = 1.3066; }; }
        { type = "ladspa"; name = "lim"; plugin = "fast_lookahead_limiter_1913"; label = "fastLookaheadLimiter";
          control = { "Input gain (dB)" = 0.0; "Limit (dB)" = -3.0; "Release time (s)" = 0.1; }; }
      ];
      links = [
        { output = "hpL1:Out"; input = "hpL2:In"; }
        { output = "hpR1:Out"; input = "hpR2:In"; }
        { output = "hpL2:Out"; input = "lim:Input 1"; }
        { output = "hpR2:Out"; input = "lim:Input 2"; }
      ];
      inputs = [ "hpL1:In" "hpR1:In" ];
      outputs = [ "lim:Output 1" "lim:Output 2" ];
    };
    "capture.props" = {
      "node.name" = "speaker_protect_in";
      "media.class" = "Audio/Sink";
      "audio.channels" = 2;
      "audio.position" = [ "FL" "FR" ];
      "priority.session" = 2000;
      "priority.driver" = 2000;
      # Initial volume 0.85 (wpctl's cubic scale: 0.85^3 = 0.614 linear). It only applies when
      # WirePlumber has no stored volume for "Speakers (protected)": its stream-properties
      # state wins after the first change. A failed parse only logs a warning.
      "node.param.Props" = { channelVolumes = [ 0.614125 0.614125 ]; };
    };
    "playback.props" = {
      "node.name" = "speaker_protect_out";
      "node.passive" = true;
      "audio.channels" = 2;
      "audio.position" = [ "FL" "FR" ];
      "target.object" = rawSink;
    };
  };
in
{
  services.pipewire.wireplumber.extraConfig."52-aspire-speaker-protect" = {
    # software-dsp isn't part of WirePlumber's default profile.
    "wireplumber.profiles" = { main = { "node.software-dsp" = "required"; }; };
    "node.software-dsp.rules" = [{
      matches = [{ "node.name" = rawSink; }];
      actions.create-filter = { filter-graph = filterArgs; hide-parent = true; };
    }];
    # Raw sink gain fixed at unity: our UCM gives the speaker port no hardware mixer element (PA is
    # set to 6 = 0 dB once by the UCM sequence), so the sink volume is software, and
    # channelmix.lock-volumes makes it ignore every volume/mute change (it stays at 1.0).
    "monitor.alsa.rules" = [{
      matches = [{ "node.name" = rawSink; }];
      actions.update-props = {
        "channelmix.lock-volumes" = true;
        "priority.session" = 100;
        "node.description" = "Speakers (raw, fixed gain)";
      };
    }];
  };
  # LADSPA limiter (swh-plugins ships fast_lookahead_limiter_1913.so). PipeWire and WirePlumber
  # get separate LADSPA_PATHs in NixOS; the filter-chain now runs inside WirePlumber, so it
  # needs the plugin in wireplumber's list (gen 11: missing -> no protected sink at all).
  services.pipewire.extraLadspaPackages = [ pkgs.ladspaPlugins ];
  services.pipewire.wireplumber.extraLadspaPackages = [ pkgs.ladspaPlugins ];
}
