# Mic-channel test — gen23 (2026-12-03)

One-shot gen23, branch `fix/mic-channel` @ `f7aa416`
(worktree `../snapdragon-nix-wt/mic-channel`, toplevel `jvmdh64w…`).
Change: `aspire14.nix` UCM `VA DMIC MUX0 = DMIC0` (deck) +
`mic-nr.nix` option `aspire.mic.channel = "deck" | "lid"` (default `deck`; channel-select FC before EC since WebRTC capture is always mono; EC-off path selects in the ns mixer instead of summing).

| Check | Result | Evidence |
|---|---|---|
| Nodes present | PASS | `aspire_mic_chsel` / `aspire_mic_ec` / `aspire_mic_ns` in sddm `wpctl` / `pw-cli` |
| Raw capture `cap.sh 1 4` (ch0 DMIC0 deck / ch1 DMIC3 lid) | PASS | ch0 deck −51.3 dB full, HF-clean; ch1 lid −46.2 dB with 4–16k hump (−48.9 vs −65.7); band correlations ~0.01 / −0.13 (distinct); zero% 0 |
| NS path | PASS | `pw-record --target aspire_mic_ns_source` → live 1.04 MB wav |
| Default source (anonymous seat) | nuance, not a regression | raw/headset only, filter nodes bind on demand — same as gen19 in an idle seat; desktop-default caching check remains for a logged-in seat |

Verdict: **PASS** — deck default = clean mic, no comb-filter sum.
Not merged, not default. Next: tap test with a person.
