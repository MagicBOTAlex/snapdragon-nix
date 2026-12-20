# Handoff: more than one real internal mic (branch `fix/mics2`)

_2026-12-03, botsnap live on gen `z2wcl1pa…-nixos-system-botsnap` (kernel 7.3.3, DT with dmic23 pinctrl + mic power routes,
UCM Mic = DMIC2/DMIC3, mic-nr.nix chain active). Stopped early (project handover). **No config change on this branch
yet, nothing built or deployed.** Only this note and the measurement scripts in `tools/mics2/` are committed._
Labels: **[V]** measured, **[I]** inferred.

## Goal
Get two (ideally three) *different* real microphones into PipeWire instead of today's DMIC2+DMIC3, which are one signal
, then adapt UCM and the mic-nr.nix chain (EC + DeepFilterNet).

## Measurements (2026-12-03) **[V]**
Method: arecord as root on `hw:0,3` (S16, 48 kHz, 2 ch) while the PipeWire raw-mic node was suspended, VA DMIC MUX0/1 swept,
VA_DEC0/1 Volume 100. Speech stimulus: `/tmp/say.wav` (espeak, 6.3 s) via `pw-play --target speaker_protect_in --volume 0.3`
as sddm (protected sink at 0.85). Scripts: `tools/mics2/cap.sh` (laptop), `ana.py` (levels + band correlation),
`sp.py` (speech component vs the source clip), `xc.py` (inter-channel lag), `spec.py` (octave spectrum).

Gotcha: starting playback re-applies the UCM Mic enable sequence (MUX back to DMIC2/DMIC3) within ~0.5 s.
`cap.sh` re-asserts the MUXes every 0.2 s during speech captures.

Quiet room, RMS dBFS after 0.2 s:

| MUX0 / MUX1 | ch0 | ch1 | correlation (100-300 / 300-1k / 1-4k / 4-16k Hz) |
|---|---|---|---|
| DMIC0 / DMIC1 | -43.5 | **-4.7 (white noise)** | 0.02 / 0.02 / 0.02 / 0.02 |
| DMIC0 / DMIC2 | -51.3 | -46.6 | **0.74 / 0.01 / -0.07 / -0.06** (distinct mics; only LF room rumble coherent) |
| DMIC0 / DMIC3 | -51.6 | -46.6 | 0.74 / -0.06 / -0.04 / -0.06 (same as DMIC2) |
| DMIC1 / DMIC2, DMIC1 / DMIC3 | -4.7 noise | -46 | ~0 |
| DMIC2 / DMIC3, DMIC3 / DMIC2 | -40…-45 | identical | **1.000 in every band, lag 0** |
| DMICx / ZERO | | exact 0 | |

Spectra (octave bands): DMIC0 falls smoothly to about -35 dB re. LF above 8 kHz. DMIC2/3 has a hump at 8-16 kHz,
about +25 dB over DMIC0, caused by a **narrow tone at ~11.15 kHz** (+40 dB over the local median, slightly wandering).
Possibly coil whine (panel/backlight or VRM) or a PDM idle tone **[I]**.

Speaker speech (300-6000 Hz component fitted to the source clip, capture DMIC0 / DMIC2):
- DMIC2: speech component -45.6 dBFS (normalized correlation 0.59)
- DMIC0: -56.8 dBFS (correlation 0.42, more reverberant), so **11 dB less speaker pickup**
- Inter-channel peak at |lag| 74-99 samples (1.5-2 ms), DMIC0 later. Too long for a direct-path difference, so it's
  reflections. Not usable for locating the mics.

### Conclusions
- **Distinct real mics reachable today: DMIC0 and DMIC2/DMIC3 (one mic).** DMIC1 is never a usable signal: random
  bits, even with every bias rail on and both DMIC clocks running (MUX DMIC1 + DMIC3).
- Why DMIC2 ≡ DMIC3 **[I]**: only one mic drives data line gpio9. In the other clock half the line isn't driven and
  holds its last bit, so the other edge samples the same bitstream. Gpio7 instead returns random bits in the DMIC1 slot.
  That suggests *something* is on that slot but it outputs garbage (not a quiet undriven line).
- Matches Windows' lane use **[I]**: chmixer 4→3 uses lanes 1, 3, 0 and skips lane 2. With lane = DMIC index:
  - mic2 (deck/palm rest) = DMIC0
  - mic0 (lid, y = -33) = **DMIC1** (broken on Linux)
  - mic1 (lid, y = +33) = **DMIC3**
  - DMIC2 = unused = the held-copy slot.
  So the real lid pair is probably DMIC1 + DMIC3, and DMIC1's mic doesn't produce valid data under Linux.
- Leading suspect for DMIC1 **[I]**: the DMIC clock. The DT has `qcom,dmic-sample-rate = <4800000>` (VA MCLK 9.6 MHz / 2).
  - Many MEMS mics are specified only up to ~3.3 MHz. An out-of-spec clock can give garbage (DMIC1) or tones (the 11 kHz tone on DMIC3).
  - The x1e001de devkit and the Lenovo IdeaPad Slim 3 use 2.4 MHz.
  - Other possibilities: the lid mic0 is clocked by gpio8 but its data lands on gpio7 (phase mismatch), or a power rail we don't switch.
- I didn't look at DMIC6/7 (lpass gpio17/18, pinctrl `dmic4_clk/data`). DMIC4/5 is impossible: gpio12 is the WSA speaker reset.

## Topology (not started)
- Romulus' MultiMedia4 capture is 1-2 ch, so 3 mics need a different topology.
- Next: check linux-firmware `qcom/x1e80100/` and audioreach-topology for an X1E topology with a 3-4 ch VA capture and the same
  WSA2 + WCD + VA layout. Candidates: CRD, T14s, Yoga 7x `*-tplg.bin`; inspect with `tplgtool2`/`alsatplg -d`.
  Alternatively, build one from audioreach-topology m4 (nixpkgs: check `audioreach-topology`).
- Low priority until DMIC1 works: with only 2 real mics, 2 ch is enough.

## Proposed changes (not implemented)
1. **UCM** (`aspire14.nix`, `Acer-Aspire-AI-MicEnableSeq.conf`): `VA DMIC MUX0 = DMIC0`, `MUX1 = DMIC3`
   (deck + lid, two real mics), instead of DMIC2/DMIC3.
2. **mic-nr.nix**: stop summing. The two mics are ~30 cm apart, so a sum comb-filters the talker.
   - Feed EC/DFN from one channel, with an option `aspire.mic.channel = "lid" | "deck"`.
   - Lid (FR/DMIC3) has the 11 kHz tone and more speaker echo. Deck (FL/DMIC0) is cleaner but nearer the keyboard.
   - Choose the default after a talker test (below). Keep the +6 dB gain (mixer Gain 2.0 on one channel).
   - WebRTC EC currently downmixes (FL+FR)/2. Pin its capture to one channel (`audio.position = [ FR ]` or a channelmix
     before it), or keep EC 2-ch and pick the channel in the filter-chain.
3. **DTB-only test**: `qcom,dmic-sample-rate = <2400000>` in `dts/aspire14-dmic.dtsi` (`&lpass_vamacro`). Boot that
   generation, then repeat the DMIC1 / DMIC3 sweep:
   - If DMIC1 becomes a real mic that's distinct from DMIC3 (correlation < 0.5 above 1 kHz), and the 11 kHz tone
     goes away, then the lid pair is DMIC1 + DMIC3 → UCM MUX0 = DMIC1, MUX1 = DMIC3. 66 mm broadside, so a sum is OK.
   - Then pursue the 3-ch topology for DMIC0.

## Test plan
1. `sudo sh tools/mics2/cap.sh <mux0> <mux1> <name>` on the laptop (copy it to /tmp first; the item numbers are
   ZERO=0, DMIC0=1 … DMIC3=4). Add a 4th arg `1` for the speech stimulus (≤10 s, protected sink).
   Copy `/tmp/mics2/*.wav` back and run `python3 tools/mics2/ana.py *.wav`.
2. Tap test (needs a person): record DMIC0 / DMIC3, tap the lid bezel left and right of the webcam, then the palm rest
   left and right. This confirms which line is lid and which is deck.
3. Talker test: speak at 50 cm and compare the per-channel SNR and the timbre. This picks the default for `aspire.mic.channel`.
4. 11 kHz tone: vary the display brightness during a quiet DMIC3 capture. If the tone moves or changes, it's panel whine.

## State on the laptop
Restored. VA DMIC MUX0/1 = DMIC2/DMIC3 (3/4) and VA_DEC0/1 Volume 100, as found. The sddm pipewire, pipewire-pulse and
wireplumber were never stopped. Defaults are unchanged (aspire_mic_ns_source, speaker_protect_in). `/tmp/mics2*` was removed;
`/tmp/say.wav` (pre-existing) was left.

## Risks
- The 2.4 MHz DMIC clock is untested on this board. It could degrade DMIC0. It's DTB-only, so roll back by booting the previous generation.
- The changes to UCM and mic-nr alter the default mic for KDE and apps. Run the talker test before choosing the default.

## Addendum 2026-12-03 — mics3 2.4 MHz FAIL (gen22)

One-shot gen22, branch `fix/mics3` @ `90683a7`
(toplevel `c3a23849…`), DT-only `qcom,dmic-sample-rate = <2400000>`
(live-verified `0x249f00`); 8 quiet captures, details in
`notes/test-mics3.md`.

- DMIC1/DMIC3 decorrelated: r = −0.063 (1–4k) / −0.011 (4–16k),
  RMS −47.1 / −43.8 dB — plausible levels, not the old flat −4.7 dBFS
  garbage, but identity unproven.
- 11.4 kHz tone **persists**: 24.3 dB peak on DMIC3 at 11.44–11.47 kHz,
  ~32 dB above DMIC0 (shifted 11.15 → 11.45 kHz, not gone — clock
  hypothesis for the tone falsified).
- DMIC2 ≡ DMIC3 persists exactly (r = 1.000 all bands, identical
  −41.5 / −41.5 RMS, q06/q07).

Verdict: **2.4 MHz ruled out** for the tone and the lid-pair collapse.
What's next: tap test (person) + speech test to confirm DMIC1 is a real
mic; mic-channel option `aspire.mic.channel` being built separately;
DMIC6/7 still unchecked; 3-ch topology still needed for three mics.

## Addendum 2026-12-03 (2) — mic-channel gen23 PASS

One-shot gen23, branch `fix/mic-channel` @ `f7aa416`
(worktree `../snapdragon-nix-wt/mic-channel`, toplevel `jvmdh64w…`), details in
`notes/test-mic-channel-gen23.md`. Change: `aspire14.nix` UCM
`VA DMIC MUX0 = DMIC0` (deck) + `mic-nr.nix` `aspire.mic.channel =
"deck" | "lid"` (default `deck`; channel-select FC before EC since
WebRTC capture is always mono; EC-off path selects in the ns mixer
instead of summing).

- Nodes `aspire_mic_chsel` / `aspire_mic_ec` / `aspire_mic_ns` present in
  sddm `wpctl` / `pw-cli`.
- Raw capture `cap.sh 1 4`: ch0 DMIC0 deck −51.3 dB full, HF-clean; ch1
  DMIC3 lid −46.2 dB with 4–16k hump (−48.9 vs −65.7); band correlations
  ~0.01 / −0.13 (distinct); zero% 0.
- `pw-record --target aspire_mic_ns_source` produced a live 1.04 MB wav.
- Default-source nuance: anonymous seat shows raw/headset only, filter
  nodes bind on demand — same as gen19 behavior in an idle seat, NOT a
  mic-channel regression; desktop-default caching check remains for a
  logged-in seat.

**Verdict: PASS** — deck default = clean mic, no comb-filter sum. Not
merged, not default. Tap test with a person still pending; then merge
`fix/mic-channel` (next structural step).
