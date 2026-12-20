# DSP speaker protection: SP module in the speaker graph (2026-12-05, gen 92)

## Result
The ADSP's AudioReach speaker protection module (SP, `MODULE_ID_SPEAKER_PROTECTION`
0x070010E2) runs in the WSA speaker graph with a full static calibration (thermal and
excursion model, R0/T0; 18 params, 5888 bytes). Verified without producing sound
(`lab/tools/laptop/sptest.sh`): graph open, prepare and 3 s of `/dev/zero` with the WSA
digital mutes on, digital volumes 0, both WSA884x DACs off and PA volume 0.

| topology (loaded via firmware_class.path + card rebind) | result |
|---|---|
| stock (Romulus copy) | ok, no APM errors |
| + SP, operating mode only | ok |
| + SP with the calibration blob | ok; 18 more `q6apm_send_cmd_sync` calls than without (blob sent in batches) |

The calibration values come from the vendor's audio calibration data and stay outside this
repo (`~/Downloads/acer/speaker-protection-linux/`, with the splice tool `build/mksp.py`).
The system topology is unchanged; SP is not enabled by default.

## Kernel: patch 2632
`ASoC: qcom: audioreach: fix module config blobs, send them to SP and SP_VI`
- `audioreach_get_module_priv_data()` treated the blob size (bytes, header included) as a
  word count: it allocated and copied 16 + 4*size bytes, reading past the widget's private
  data. `audioreach_set_module_config()` sent 16 bytes past the blob.
- GPR sends with `rpmsg_trysend()` (no larger glink intent is requested), so a 5.9 KB
  in-band `APM_CMD_SET_CFG` failed with -EBUSY before reaching the DSP ("Failed to set
  media format -16"). The blob is now sent in batches of whole params (<= 3 KiB).
- SP and SP_VI get their blob before the operating mode. No shipped topology uses blobs,
  so existing graphs are unchanged (stock run above).

## What is still missing for real protection (needs sound to validate)
SP alone has no feedback: the VI-sense path (SP_VI) is what tracks voice-coil temperature
and excursion. Missing pieces:
1. `wsa884x`: VISENSE (port 5) and CPS (port 6) are declared as sink ports; they need to be
   source ports with a capture DAI and a TX SoundWire stream.
2. DT: a `WSA_CODEC_DMA_TX_0` capture link (amps DAI 1, swr0, WSA macro VI DAI) and
   `WSA_AIF_VI Mixer` routing; machine driver fixup for the 4-channel (V1 I1 V2 I2) BE.
3. Kernel `audioreach_speaker_protection_vi()` rejects more than 2 channels (V/I pairs).
4. Control links (IMCL) between SP_VI and SP: no topology token or kernel support today.
5. A VI graph in the topology, started together with the speaker graph.
6. The IV-sense ADC itself is never enabled: `wsa884x` programs the VSENSE/ISENSE gains at
   init (`WSA884X_VSENSE1`/`ISENSE2`) but never writes the IV-sense enable block
   (`WSA884X_EN` stays at its reset value 0x10). The enable sequence is not in the upstream
   driver.
The VI sense ADC measures the speaker's own voltage and current, so with the amplifier off
a working and a broken VI path both read zero: none of this can be validated, or even
distinguished from a broken implementation, without playing sound. The kernel gain caps and the userspace
high-pass/limiter (`nixos/speaker-protect.nix`) remain the protection.

## DSP-side feedback test with a stand-in VI source: crashes the ADSP (2026-12-05, gen 93)
To test SP_VI and the SP_VI <-> SP control link without the amplifier VI path, a test
topology put SP_VI (0x070010E3, with its static calibration) behind the VA mic codec DMA
(device110) and added the control link (APM param 0x08001061, intent 0x08001204) to SP's
config. Opening the mic capture and then the silent, muted speaker playback
(`CAPTURE=1 sptest.sh DIR`) crashed the ADSP without the control link already:

    qcom_q6v5_pas 6800000.remoteproc: fatal error received:
      err_qdi.c:1205:EX:audio_process:0x2:GC_4018:...   (GC_4018 = the mic container)

and the run with the control link took the system down (reboot into the default
generation). SP_VI does not tolerate a non-VI input (2-channel mics instead of the
4-channel V1 I1 V2 I2 stream at 48 kHz it is calibrated for), so the feedback half cannot be
exercised without the real WSA884x VI stream, which in turn needs the amplifiers playing.
Do not load these test topologies again; they are kept only as evidence
(`~/Downloads/acer/speaker-protection-linux/build/SPVI-*-tplg.bin`).

## Lead for the next (audible) session
Upstream VI-sense design (2025, "ASoC: codecs: wsa88xx: Correct VI sense channel mask",
Krzysztof Kozlowski): the amplifier's VISENSE port stays in the playback SoundWire stream
(`SpkrLeft/Right VISENSE Switch`), with `wsa884x_pconfig[VISENSE].ch_mask` = 0x1; the VI data
is picked up on the master's capture ports and leaves through the WSA macro's
`WSA_AIF_VI` capture DAI (`WSA_AIF_VI Mixer WSA_SPKR_VI_1/2`) -> `WSA_CODEC_DMA_TX_0`.
So point 1 above may only need the VISENSE switch plus a WSA_CODEC_DMA_TX_0 capture link,
not a new source port in wsa884x. Start there, at low volume, and check that the captured
4-channel stream is non-zero before putting SP_VI behind it (it crashes the ADSP otherwise).
