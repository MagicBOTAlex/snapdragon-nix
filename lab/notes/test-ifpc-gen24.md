# IFPC (gpu-exp) test — gen24 (2026-12-03)

One-shot gen24 (`aspire14-gpu-exp`, toplevel `dmjg8d8j…` — IFPC patch 2620 + eDP bpp patch 2621). Split config kept one-shot, not default.

| Check | Result | Evidence |
|---|---|---|
| Boot | PASS | `IFPC enabled` in dmesg |
| GMU | PASS | GMU v4.6.4; NO hang / fence / recover lines |
| eDP bpp (2621) | PASS | `bpp=24` |
| Vulkan (vkmark headless) | PASS | Score 10220 (gen10 was 7951 — different run conditions, no perf regression signal) |
| Visual corruption check | ❔ pending | No camera check ran; nobody logged in — NOT checked, do not overclaim |
| Suspend ×3 | NOT done | Deferred |
| Power A/B (unplugged, fixed brightness) | NOT done | Needs an unplugged run with the HA plug token — ask the owner |

Verdict: **functional PASS** — keep the split (`aspire14-gpu-exp` one-shot) pending suspend + soaks + power A/B.
