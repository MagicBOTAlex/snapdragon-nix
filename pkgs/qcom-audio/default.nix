# The sound drivers of this laptop that carry local patches, rebuilt out of
# tree as one replacement module package, so none of these patches has to be
# rebased before a kernel bump can build.
#
# DSP speaker protection with V/I feedback (group audio-vi), patches by
# Kirill Mitrofanov <kmitrqq@gmail.com> from github.com/justririll/x1e-speakers
# (commit 83c4f1f, GPL-2.0-only), kept verbatim:
#   2661, 2662  wsa884x: both V/I sense channels and the "SPKR VI" capture DAI
#   2663        q6apm-dai: S32_LE capture
#   2664-2667   audioreach/topology (in snd-q6apm): module config blobs,
#               control links and the SP_VI channel map
# SoundWire controller stability (group audio):
#   2674  audioreach: 3-channel capture channel map
#   2675  soundwire-qcom: disable the IRQ before gating the clock in runtime
#         suspend (upstream 6c067677192f)
#   2676  soundwire-qcom: wait for the frame generator to stop after
#         ClockStopNow before gating the SoundWire clock; gating it early
#         cut frames and detached the WSA884x amps or WCD938x until reboot
# Hibernation fixes that make the sound stack reloadable (group hibernate,
# nixos/hibernate.nix unloads audio around the image):
#   2631  q6dsp-lpass-clocks (in snd-q6dsp-common): drvdata before registering
#   2643  wcd938x: the IRQ domain is removed on unbind
#   2644  soundwire-qcom: the IRQ mapping is disposed of on remove
#   2646  soundwire-qcom: runtime PM is disabled on remove
#   2648  q6apm: the unmap command completes with its own opcode
#
# One package rather than one per driver: the audio-vi patches only work
# together (wsa884x, q6apm-dai and the topology code all take part in the
# V/I feedback path), and if any patch stops applying the whole set falls
# back to the stock drivers at once, never a mix of patched and stock code.
# On such a fallback sound still plays, but without speaker protection
# feedback, and unloading audio around hibernation becomes slow (2648) or
# oopses on the next SoundWire probe (2646) until the patches are rebased.
#
# 2666 also adds four topology token numbers to
# include/uapi/sound/snd_ar_tokens.h. That header is copied and patched with
# the drivers (headerDirs); only audioreach.c and topology.c use the new
# numbers, and no stock module shares anything that 2666 changes in
# audioreach.h (struct audioreach_module is only used inside snd-q6apm).
#
# None of these modules is in the initrd.
{ lib, stdenv, kernel, patchutils, disabledGroups ? [ ] }:

import ../../kernel/replacement-module.nix { inherit lib stdenv kernel patchutils; } {
  name = "qcom-audio";
  inherit disabledGroups;
  dirs = [
    "sound/soc/codecs"
    # all of sound/soc/qcom: the qdsp6 headers include ../common.h
    "sound/soc/qcom"
    "drivers/soundwire"
  ];
  headerDirs = [ "include/uapi/sound" ];
  # Only the patched modules, with the object lists of the directories' own
  # Makefiles; the directories hold many unrelated drivers.
  kbuild = {
    "sound/soc/codecs" = ''
      snd-soc-wcd938x-y := wcd938x.o
      snd-soc-wsa884x-y := wsa884x.o
      obj-m += snd-soc-wcd938x.o snd-soc-wsa884x.o
    '';
    "sound/soc/qcom" = "obj-m += qdsp6/";
    "sound/soc/qcom/qdsp6" = ''
      snd-q6dsp-common-y := q6dsp-common.o q6dsp-lpass-ports.o q6dsp-lpass-clocks.o
      snd-q6apm-y := q6apm.o audioreach.o topology.o
      obj-m += snd-q6dsp-common.o snd-q6apm.o q6apm-dai.o
    '';
    "drivers/soundwire" = ''
      soundwire-qcom-y := qcom.o
      obj-m += soundwire-qcom.o
    '';
  };
  kos = [
    "snd-soc-wcd938x.ko"
    "snd-soc-wsa884x.ko"
    "snd-q6dsp-common.ko"
    "snd-q6apm.ko"
    "q6apm-dai.ko"
    "soundwire-qcom.ko"
  ];
  configFlags = [
    "SND_SOC_WCD938X"
    "SND_SOC_WSA884X"
    "SND_SOC_QDSP6_COMMON"
    "SND_SOC_QDSP6_APM"
    "SND_SOC_QDSP6_APM_DAI"
    "SOUNDWIRE_QCOM"
  ];
  w1 = true;
  description = "Qualcomm sound drivers with speaker V/I feedback and the hibernation reload fixes (replacement module)";
}
