# Kernel oopses on botsnap — task 1 (pinctrl debugfs + CAMSS), gen 21

_2026-12-03. Laptop `botsnap`, boot of 03:09 CET, kernel `7.3.3 #1-NixOS`, default
generation 21 = `aspire14-trim`
(`/nix/store/9k6wvf0dw5jygr6ihwk425y4g0d6k8gq-nixos-system-botsnap-26.11.20260920.44a9189`).
Kernel source tree: `/nix/store/5ipgai09n7shy6zl8lh14ljiiyrja3hi-source` (jglathe 7.3.3 as
used by `crossKernel`; obtained with
`nix eval --raw --expr '...packages.x86_64-linux.cross-kernel.src.outPath'`). Post-fix
verification was done later on the promoted gen 25 — see the last section._

## 1a — `pinmux-pins` oops: status on gen 21

> **Scope of the fix — read this first.** The oops did **not** reproduce on a clean gen 21
> boot, so patch 2622 is **defensive hardening** (a bounded group selector), **not** a
> demonstrated before/after fix. The gen 8 trace was never saved (only the two-line summary
> in `notes/test-webcam-gen8.md` / `test-iris-npu-gen8.md`); the faulting instruction from
> that report is `msm_get_group_name+0x30  ldr x0,[x0,x1]` with `x1 = group * 0x48`, and
> 2622 removes that wild-index path so such a selector can no longer oops the kernel. The
> post-patch boot only shows that the code path stays safe, not that a pre-patch crash was
> cured on this machine.

### Reproduction attempt (this boot)

```
$ sudo sh -c 'cat /sys/kernel/debug/pinctrl/*/pinmux-pins > /dev/null'; echo rc=$?
rc=0
```

All ten controllers were read to the end (the file is consumed completely; last lines
verified):

| controller | lines | pins | last line |
|---|---|---|---|
| `6e80000.pinctrl` (LPASS LPI) | 25 | 23 | `pin 22 (gpio22): (MUX UNCLAIMED) (GPIO UNCLAIMED)` |
| `c42d000.spmi:pmic@0…gpio@8800` | 8 | 6 | `pin 5 (gpio6): (MUX UNCLAIMED) …` |
| `…pmic@1…` | 14 | 12 | `pin 11 (gpio12): (MUX UNCLAIMED) …` |
| `…pmic@2…` | 10 | 8 | `pin 7 (gpio8): (MUX UNCLAIMED) …` |
| `…pmic@3…` | 12 | 10 | `pin 9 (gpio10): regulator-edp-bl … function normal group gpio10` |
| `…pmic@4…` | 12 | 10 | `pin 9 (gpio10): (MUX UNCLAIMED) …` |
| `…pmic@5…` | 12 | 10 | `pin 9 (gpio10): (MUX UNCLAIMED) …` |
| `…pmic@8…` | 10 | 8 | `pin 7 (gpio8): (MUX UNCLAIMED) …` |
| `…pmic@9…` | 10 | 8 | `pin 8 (gpio8): regulator-rtmr0-1p8 … function normal group gpio8` |
| `f100000.pinctrl` (TLMM) | 244 | 242 | `pin 241 (SDC2_DATA): UNCLAIMED` |

Result: **no oops**. `sudo dmesg | grep -c 'Oops\|Unable to handle\|BUG:'` = **0**.
Taint remained `G O` (G = proprietary module, O = OOT module, from `acer_aspire_ai_ec` and
`qcom_battmgr`), i.e. **not `D`**:

```
[    4.584800] CPU: 4 UID: 0 PID: 108 Comm: kworker/u34:4 Tainted: G           O        7.3.3 #1-NixOS PREEMPTLAZY
[    4.584803] Tainted: [O]=OOT_MODULE
```

All of this is from the 03:09 boot of gen 21; the laptop was rebooted at ~03:45 into another
agent's test generation *after* the evidence was captured. Full logs on the dev host:
`/tmp/opencode/t1/dmesg-pre.log` and `dmesg-post.log`.

I also unbound and rebound the OV05C10 sensor (it owns the `cam_aon` mux on TLMM pin 100,
so its pinctrl `default` state is enabled/disabled at runtime) and read `pinmux-pins` again
while the pin was unclaimed: also no oops, camera back to
`pin 100 (GPIO_100): device 5-0010 function cam_aon group gpio100` after rebind. So the
crash is **not reproducible from a clean gen 21 boot**; the gen 8 report stands as the only
occurrence (full trace was not saved then — only the summary below).

### The gen 8 occurrence and what the faulting instruction is

`notes/test-webcam-gen8.md` / `notes/test-iris-npu-gen8.md`: at 217.78 s, a root `cat` of
`pinmux-pins` produced `Unable to handle kernel paging request`, **level 1 translation
fault**, in `msm_get_group_name+0x30`, tainting the kernel `D`.

Verified against the gen 21 kernel image
(`/nix/store/brhq6z2v6zdhcsljrm31li2cz8rachdf-linux-aarch64-unknown-linux-gnu-7.3.3/`, the
`kernel` of the 9k6wvf… toplevel; `System.map`: `msm_get_group_name = ffff8000809c8b68`),
decoded at the corresponding file offset:

```
9c8b80:  bl      0x9b9a10              ; pinctrl_dev_get_drvdata() -> pctrl
9c8b84:  ldr     x0, [x0, #824]        ; pctrl->soc           (offset 824)
9c8b88:  mov     w2, #0x48             ; sizeof(struct msm_pingroup)
9c8b8c:  ldr     w1, [sp, #28]         ; group
9c8b90:  ldr     x0, [x0, #32]         ; soc->groups         (offset 32)
9c8b94:  umull   x1, w1, w2            ; group * 0x48
9c8b98:  ldr     x0, [x0, x1]          ; <- msm_get_group_name+0x30, the faulting load
```

So +0x30 is exactly `pctrl->soc->groups[group].grp.name` with `x1 = group * 0x48`.

### Root cause

`msm_get_group_name(pctldev, group)` indexes the flat `soc->groups[]` array with the group
selector stored in the pin's mux setting (`desc->mux_setting->group`, printed by
`pinmux_pins_show()` in `drivers/pinctrl/pinmux.c`). A level 1 translation fault (wild
address, not a nearby garbage value) means that selector was far out of range — i.e. the
`mux_setting` pointer/selector was stale or otherwise invalid at read time. The neighbouring
call in the same `seq_printf` is protected:

```
pmxops->get_function_name(pctldev, desc->mux_setting->func)   /* radix tree, returns NULL */
pctlops->get_group_name(pctldev, desc->mux_setting->group)    /* unchecked array index */
```

`pinmux_generic_get_function_name()` returns `NULL` for an unknown selector; the msm group
callback has no equivalent guard. Nothing in the normal map path produces an out-of-range
selector (`pinmux_map_to_setting()` → `pinctrl_get_group_selector()` is bounded by
`get_groups_count()`), so this is a robustness bug, not a valid-state bug: any stale mux
setting takes the kernel down when debugfs is read. Upstream has no fix for it (the driver
and `pinmux.c` are byte-identical to Linus' master apart from coding-style cleanups; checked
2026-12-03), and the May 2025 "pinctrl: qcom: several fixes" series (Dmitry Baryshkov) only
addresses GPIO hogs.

### Fix: patches/2622-pinctrl-qcom-msm-bound-check-the-group-selector.patch

Bounds-check the selector in both `pctlops` callbacks, matching the generic callbacks:

```c
static const char *msm_get_group_name(... unsigned group)
{
	struct msm_pinctrl *pctrl = pinctrl_dev_get_drvdata(pctldev);

	if (group >= pctrl->soc->ngroups)
		return NULL;

	return pctrl->soc->groups[group].grp.name;
}
```

and `msm_get_group_pins()` returns `-EINVAL` for the same condition. `pinmux-pins` then
prints `(null)` (kernel `vsnprintf` handles a NULL `%s`) and the rest of the table stays
readable instead of oopsing. No behaviour change for valid selectors.

Wired into `flake.nix` → `crossKernel.kernelPatches` (same place as 2621), so it is in
`aspire14-trim` as well as `aspire14`:

```
$ nix eval --json --expr 'map (p: p.name) ...cross-kernel.kernelPatches'
[... "drm-msm-dp-edp-bpp", "pinctrl-qcom-msm-group-bounds", "media-i2c-ov05c10", ...]
```

### Build and deployment

Two `aspire14-trim` toplevels were built from this tree:

- `/nix/store/plirsbv00imiia1scp0avb1qj503j998-nixos-system-botsnap-26.11.20260920.44a9189`
  — the one that was **deployed and tested**, then promoted to the laptop's **DEFAULT**
  (gen 25, boot entry `nixos-ff8d2762…`, Current = Default). Coordinator-verified on that
  boot: all 10 `pinmux-pins` reads rc=0; `Tainted = 4608` (= WARN + OOT, **no DIE bit**);
  `vfe_src_pad_code` count 0; camss lines 4 (3 TPG + modules); pstore backend registered and
  empty. This is the build that produced the acceptance evidence.
- `/nix/store/mhx8sxjhs5xgv36afvxhcnh4605v2wbr-nixos-system-botsnap-26.11.20260920.44a9189`
  — a later closure built after `flake.nix` gained the T2/T5/T6 hunks; **not deployed and
  not needed** (same pinctrl patch; differs only by unrelated tree changes).

Both carry the patch. In the second build's kernel:

```
$ nix build --impure --option extra-platforms aarch64-linux -o result-t1 \
    .#nixosConfigurations.aspire14-trim.config.system.build.toplevel
$ readlink result-t1
/nix/store/mhx8sxjhs5xgv36afvxhcnh4605v2wbr-nixos-system-botsnap-26.11.20260920.44a9189
```

Kernel output: `/nix/store/8drfaiq1ysmyd2h2afvy2cyghxwi0n3h-linux-aarch64-unknown-linux-gnu-7.3.3/`
(`$toplevel/kernel` → its `Image`). The patch is really in that build:

- kernel derivation `hflv2hlqyc4y1zjl6h9rc8lf46hbrhsr-linux-aarch64-unknown-linux-gnu-7.3.3.drv`
  lists `vny7x7rlya4hmv217a609nnqaj7xdr8m-2622-pinctrl-qcom-msm-bound-check-the-group-selector.patch`
  in both `srcs` and `patches`;
- that store patch has the same SHA-256 as the repo file:
  `43eb50e2242154643cb5a93e0c7c324f01639c5f74da449e4b0a9b4f3668978c`;
- `msm_get_group_name` in the new `Image` (System.map `ffff8000809c8b78`) starts with the
  range check, unlike the old image above:

```
18:  bl      0x...                 ; pinctrl_dev_get_drvdata
1c:  ldr     x0, [x0, #824]        ; pctrl->soc
20:  ldr     w1, [sp, #28]         ; group
24:  ldr     w2, [x0, #40]         ; soc->ngroups
28:  cmp     w2, w1
2c:  b.ls    0x4c                  ; group >= ngroups -> return NULL
30:  mov     w2, #0x48
34:  ldr     x0, [x0, #32]         ; soc->groups
38:  umull   x1, w1, w2
3c:  ldr     x0, [x0, x1]          ; only for a valid selector now
...
4c:  mov     x0, #0                ; NULL
```

The deployed `plirs…` kernel is
`/nix/store/d9hsrg99r44skc73vk5b8276mw1v9wvc-linux-aarch64-unknown-linux-gnu-7.3.3/Image`
(verified above to contain the same range check); that is the image whose post-boot read the
coordinator checked.

## 1b — CAMSS warnings on gen 21

`sudo dmesg | grep -c camss` = **4**; after removing the `Modules linked in:` line (it
contains the `qcom_camss` module name) there are exactly **three** real messages:

```
[    4.458745] qcom-camss acb7000.isp: Entity type for entity msm_tpg0 was not initialized!
[    4.458748] qcom-camss acb7000.isp: Entity type for entity msm_tpg1 was not initialized!
[    4.458751] qcom-camss acb7000.isp: Entity type for entity msm_tpg2 was not initialized!
```

- The `WARNING camss-vfe.c:418 vfe_src_pad_code: Unsupported HW version: 11` storm from
  gen 8 is **gone**: `dmesg | grep -c 'Unsupported HW version'` = **0**. Patch 2561 added
  `CAMSS_X1P42100` to `vfe_src_pad_code()` (and to `csiphy_is_gen2()`, `csiphy_init()`,
  `vfe_bpl_align_rdi()`), so no CAMSS extension is needed on gen 21.
- The three remaining lines are **cosmetic media-device warnings** and not from our patch. They come from
  `media_device_register_entity()` (`drivers/media/mc/mc-device.c:615`), which warns when a
  media entity's `function` is `MEDIA_ENT_F_UNKNOWN`. The x1p42100 CAMSS resource table
  (2561) instantiates the TPG subdevices (`tpg0/1/2`, `camss.c` `tpg_res_*`) the same way
  other SoCs do, and their entity type is left unset. The TPGs are test-pattern generators;
  nothing in this laptop's pipeline uses them, and x1e behaves identically. Not worth
  patching.

## 1c — pstore / ramoops

- Backend registers: `pstore: Registered ramoops as persistent store backend`,
  `ramoops: using 0x100000@0x900000000, ecc: 16`.
- `/sys/fs/pstore/` exists and is empty.
- 7 × `ramoops: uncorrectable error in header` at boot: ramoops scans its (empty,
  ECC-protected) record slots before any crash has been stored; harmless. Cosmetic.
- No `Kernel panic`/`Oops` records in pstore.

## Verification (done on the deployed gen 25)

The promoted one-shot boot (gen 25, `nixos-ff8d2762…`, toplevel `plirsbv0…`) was checked by
the coordinator:

```sh
for f in /sys/kernel/debug/pinctrl/*/pinmux-pins; do sudo cat $f >/dev/null || echo FAIL; done
#   -> all 10 controllers rc=0, no FAIL
sudo dmesg | grep -i taint             # -> Tainted = 4608 (WARN + OOT), no DIE bit
sudo dmesg | grep -c vfe_src_pad_code  # -> 0
sudo dmesg | grep -c camss             # -> 4 (3 TPG + "Modules linked in")
sudo ls /sys/fs/pstore/                # -> empty, ramoops backend registered
bootctl status                         # -> Current = Default = nixos-ff8d2762… (gen 25)
```

Verdict:

- **1a — PASS with a caveat.** Reading all `pinmux-pins` completes with no oops and the
  kernel is not `D`. But since the oops was never reproduced on gen 21, this PASS shows the
  code path is safe with the bounds check; it does **not** demonstrate a before/after fix.
  2622 is defensive hardening against a wild group selector.
- **1b — PASS.** HW-version warning storm gone (2561; `vfe_src_pad_code` count 0). The three
  `msm_tpg0/1/2` lines are cosmetic media-device warnings (`MEDIA_ENT_F_UNKNOWN`), unused
  TPG subdevices, same on x1e.
- **1c — PASS.** ramoops backend registered and empty; the `uncorrectable error in header`
  lines are cosmetic empty-slot scans.
