# Webcam test on generation 8 (branch `feat/webcam`)

_2026-12-02, botsnap, kernel 7.3.3 (gen 8, first boot, uptime 1–4 min during the test). Nothing was rebuilt, deployed or rebooted. No camera module was reloaded._

## Result

**No image yet.** The sensor, power sequence, CCI, DT graph and libcamera/PipeWire discovery all work. Streaming fails at `VIDIOC_STREAMON` with `-EINVAL`, before any streaming hardware is touched. The cause is a **one-line omission in the CAMSS backport (2561)**, not the driver or the DT.

| Step | Result |
|---|---|
| Modules | `ov05c10`, `qcom_camss`, `i2c_qcom_cci`, `phy_qcom_mipi_csi2`, `camcc_x1p42100`, `v4l2_cci` all loaded |
| Sensor probe | **OK**: `ov05c10 5-0010: OV05C10 chip id 0x43055610` (4.91 s). The rails (gpio37/83), reset (gpio237), MCLK4 at 24 MHz and CCI1 bus 1 @0x10 are therefore right |
| CAMSS probe | OK. Purwa resources are used: `msm_csiphy4`, `msm_csid0..2`, `msm_vfe0` (rdi0..2) and `msm_vfe1/2` (lite, rdi0..3) |
| Media graph | `"ov05c10 5-0010":0 -> "msm_csiphy4":0 [ENABLED,IMMUTABLE]`. The sensor pad is `SGRBG10_1X10/2888x1808`, with crop bounds 2888x1808 |
| **VFE RDI source pad** | **`fmt:unknown` (mbus code 0)** on every RDI. This is the bug |
| Kernel log | **119×** `WARNING camss-vfe.c:418 vfe_src_pad_code: Unsupported HW version: 11`, 13 per open of a camss subdev (udev `v4l_id`, sddm's WirePlumber, `media-ctl`, `v4l2-ctl`, `gst-plugin-scan`). The kernel is tainted W |
| `cam -l` | `1: Internal front camera (/base/soc@0/cci@ac16000/i2c-bus@1/camera@10)` |
| `cam -c1 --capture=10` (root) | libcamera falls back to an `R8` stream because the RDI code is 0 (`Unknown subdev format 0x0000`), then `/dev/video2: Failed to start streaming: Invalid argument`. No frames |
| Raw `v4l2-ctl` on `/dev/video2` (`pgAA` 2888x1808, links/formats set with media-ctl) | `VIDIOC_STREAMON returned -1 (Invalid argument)`. Same cause: the RDI source pad stays `unknown` |
| Sensor test pattern | Not reachable: the pipeline never gets to stream-on |
| `wpctl status` (botmain) | `56. ov05c10 [libcamera]` device and `57. Built-in Front Camera` source **are listed**. The 11 raw `Qualcomm Camera Subsystem [v4l2]` devices are **also listed**, so the hide rule doesn't match (see below) |
| Image, colours, orientation | **Not tested**, because there were no frames. `rotation` is still unknown |

## Root cause 1 (blocker): `vfe_src_pad_code()` doesn't know `CAMSS_X1P42100`

`drivers/media/platform/qcom/camss/camss-vfe.c` (jglathe 7.3.3, around line 341–420) has a switch on `vfe->camss->res->version`. `CAMSS_X1E80100` is in the RDI case list; the new `CAMSS_X1P42100` (enum value 11) is not. So it hits `default: WARN(...); return 0;`, and the code is 0 for every index.

As a result:
- `vfe_try_format()` sets the RDI source pad code to 0.
- At stream-on, `video_check_format()` → `video_get_subdev_format()` can't map code 0 to a pixelformat → `-EINVAL`.
- libcamera can't pick a Bayer format.

There is no userspace workaround.

2561 added `CAMSS_X1P42100` only to `vfe_bpl_align_rdi()` (line ~2016), and missed this switch.

**Fix** (add to `patches/2561-…X1P42100-CAMSS.patch`):
```diff
--- a/drivers/media/platform/qcom/camss/camss-vfe.c
+++ b/drivers/media/platform/qcom/camss/camss-vfe.c
@@ static u32 vfe_src_pad_code(struct vfe_line *line, u32 sink_code,
 	case CAMSS_8650:
 	case CAMSS_8775P:
 	case CAMSS_X1E80100:
+	case CAMSS_X1P42100:
 		switch (sink_code) {
 		case MEDIA_BUS_FMT_YUYV8_1X16:
```

**For robustness**, also add `case CAMSS_X1P42100:` next to `CAMSS_X1E80100` in `camss-csiphy-3ph-1-0.c`:
- in `csiphy_is_gen2()` (line ~1143)
- in `csiphy_init()`, using `lane_regs_x1e80100` and `regs->offset = 0x1000` (line ~1242)

The fix doesn't strictly need these. This DT gives camss a `phys` handle, so CSIPHY4 goes through the PHY-framework path: `phy-qcom-mipi-csi2` owns `acec000.phy`, and `cam_cc_csiphy4_clk`'s consumer is `acec000.phy`. The legacy `hw_ops` code with those switches isn't used. A DT without `phys` would silently program the CSIPHY with no lane table at offset 0, though.

Those are the only version switches in camss with `CAMSS_X1E80100` (`grep -n CAMSS_X1E80100 drivers/media/platform/qcom/camss/*.c`):
- `vfe.c:356`: **missing**
- `vfe.c:2016`: patched
- `csiphy-3ph-1-0.c:1143` and `:1242`: missing, legacy path only

None of the camss code has `== CAMSS_X1E80100` checks.

After this fix, the next unknowns are real hardware ones: CSIPHY settle/link at 900 MHz, the CSID/VFE on Purwa, Bayer order and rotation. Repeat the test plan from step 3.

## Finding 2: MCLK4 can't be enabled while CAMSS is suspended

Forcing the sensor on (`echo on > /sys/bus/i2c/devices/5-0010/power/control`, then restored to `auto`) gave:
```
cam_cc_mclk4_clk status stuck at 'off'   (WARN clk-branch.c:117, from ov05c10_power_on)
ov05c10 5-0010: failed to enable clock -16
```
`cam_cc_titan_top_gdsc` is `off` when camss is runtime-suspended, and the MCLK branch sits behind it. The chip-ID read at boot only worked because the GDSC was still on from boot, before genpd sync_state or unused-off.

During normal streaming camss powers TITAN_TOP first (`v4l2_pipeline_pm_get`), before the sensor's `enable_streams`, so streaming should not be affected. But these will fail the same way:
- a late sensor probe (`modprobe ov05c10` after boot, deferred probe)
- any sensor power-on outside a stream

Proposed DT fix (2516), on `camera@10`:
```dts
power-domains = <&camcc CAM_CC_TITAN_TOP_GDSC>;
```
With one power domain, the driver core attaches it, and runtime PM resume powers it before `ov05c10_power_on`. **[I]** This isn't tested, and the binding YAML would need `power-domains` (maxItems: 1).

## Finding 3: userspace

- **No dma-buf provider for SoftISP** when not on seat0: `DmaBufAllocator: Could not open any dma-buf provider` → `Failed to create software ISP, disabling software debayering`.
  - There is no `/dev/dma_heap/`, because `CONFIG_DMABUF_HEAPS_SYSTEM=m` and `CONFIG_DMABUF_HEAPS_CMA=m` are not loaded.
  - `/dev/udmabuf` is `root:kvm 0660` with a uaccess ACL. Right now that ACL is held by `sddm`, because nobody is logged in on the seat.
  - A logged-in desktop user should get udmabuf, but WirePlumber in an SSH or linger session (like botmain's now) does not.
  - `cam` as root works around it.
  - Proposed: `boot.kernelModules = [ "system_heap" ];` plus a udev rule `SUBSYSTEM=="dma_heap", KERNEL=="system", GROUP="video", MODE="0660"`. Alternatively, add `udmabuf` to the `video` group.
- **WirePlumber hide rule `50-hide-camss-v4l2` doesn't match.**
  - The rule is deployed (`wireplumber-configs/.../50-hide-camss-v4l2.conf`), but the 11 camss devices are still listed.
  - `api.v4l2.cap.driver` is filled in by the SPA v4l2 device after it opens the node, so it isn't in the udev-monitor properties that `monitor/v4l2/create-device.lua` matches against **[I]**.
  - Fix: match `device.product.name = "Qualcomm Camera Subsystem"` (udev `ID_V4L_PRODUCT`) or `device.bus-path = "platform-acb7000.isp"`, both present on the device.
- libcamera notes:
  - The sensor isn't in libcamera's properties database, and there is no CameraSensorHelper for ov05c10, so AGC uses unverified delays and gain.
  - There is no `ov05c10.yaml` tuning file, so libcamera uses `uncalibrated.yaml`.
  - The sensor has no rotation control (no `rotation` in the DT yet).
  - These are not blockers.

## Unrelated, seen in the log

- `qcom-camss acb7000.isp: Entity type for entity msm_tpg0/1/2 was not initialized!` This is a cosmetic media-entity warning from the tree's TPG code, and x1e behaves the same.
- **Oops at 217.8 s** (not from this test): a root `cat` of the pinctrl debugfs `pinmux-pins` crashed in `msm_get_group_name+0x30` (level 1 translation fault). It is a TLMM pinctrl debugfs bug, and the kernel is now tainted D. Reported to the coordinator, not investigated.
- Thermal: CPU zones reached **95 °C** at 22:54 (load 6.7 from the concurrent tests; the camera never streamed). No further camera runs were made.

## Not done

- Image check, Bayer order and rotation. These need the 2561 fix first.
- Sensor test pattern (`v4l2-ctl -d /dev/v4l-subdev18 -c test_pattern=1`). The control exists (0–4), but stream-on never gets to the sensor.

## Device and entity map (for the retest)

- `/dev/media0` (qcom-camss)
- sensor subdev: `/dev/v4l-subdev18`
- CSIPHY4: `/dev/v4l-subdev0`
- CSID0: `/dev/v4l-subdev4`
- VFE0 RDI0: subdev `/dev/v4l-subdev7`, video node `/dev/video2`

## Fix round 2 (branch `fix/webcam-2`, build-verified, NOT deployed)

_2026-12-02, built on the x86_64 host from `integration` (a462f35). Nothing was deployed and the laptop was not changed. The only laptop access was a read-only `pw-dump` to confirm the WirePlumber device properties._

### Changes

| File | Change |
|---|---|
| `patches/2561-…X1P42100-CAMSS.patch` | `case CAMSS_X1P42100:` added next to `CAMSS_X1E80100` in `vfe_src_pad_code()` (the blocker), `csiphy_is_gen2()`, and `csiphy_init()` (`lane_regs_x1e80100`, offset 0x1000). The patch was regenerated with `git diff` against the flake's kernel src (`5ipgai09…-source`) after the earlier patches in order (`drm-msm-dp-write-source-oui`, 2560). The three patches apply cleanly in order. |
| `patches/2516-…front-camera.patch` | `camera@10` now has `power-domains = <&camcc CAM_CC_TITAN_TOP_GDSC>;` |
| `patches/2560-…OV05C10….patch` | The binding YAML allows `power-domains` (`maxItems: 1`). There is no driver change; see the genpd note below. |
| `aspire14.nix` | `system_heap` added to `boot.kernelModules`, plus a udev ACL for the video group on `/dev/dma_heap/system`. The WirePlumber hide rule now matches `device.product.name = "Qualcomm Camera Subsystem"`. |

### Other `CAMSS_X1E80100` checks in camss

I grepped every `res->version` comparison in `drivers/media/platform/qcom/camss/`. Apart from the 4 switches named in this note, nothing else names X1E80100:
- the `IS_CSID_690` and `vfe-gen3` checks cover only 8775P/8300
- the ispif, csid and csiphy `==` checks cover only the old SoCs

All 4 switches now handle X1P42100 the same as X1E80100.

### OV05C10 power domain (genpd)

`i2c_device_probe()` calls `dev_pm_domain_attach(dev, PD_FLAG_DETACH_POWER_OFF | PD_FLAG_ATTACH_POWER_ON)`. For a single `power-domains` entry this goes to `genpd_dev_pm_attach()`, which powers the GDSC on before `ov05c10_probe()`. **[V]** (source)

After that, genpd's runtime-PM callbacks wrap the driver's `ov05c10_power_on`/`ov05c10_power_off`:
- the GDSC comes on before MCLK4 is enabled
- the GDSC goes off after the sensor's autosuspend

So the DT line is enough, and no driver change is needed.

**[I]** `assigned-clock-rates` (`of_clk_set_defaults`) runs before the PD attach. It only sets the rate on the MCLK4 RCG, which is not behind TITAN_TOP; the stuck clock was the branch.

### dma-buf

- `CONFIG_DMABUF_HEAPS_SYSTEM=m`, module `system_heap` (`drivers/dma-buf/heaps/Makefile`). It is now in `etc/modules-load.d/nixos.conf`, and `system_heap.ko.xz` is in the modules output.
- **Conflict found:** `npu.nix` already has `SUBSYSTEM=="dma_heap", KERNEL=="system", GROUP="fastrpc", MODE="0660"`. A second `GROUP="video"` rule would override one of the two, depending on module merge order.
- So the camera rule adds an ACL instead: `RUN+="${pkgs.acl}/bin/setfacl -m g:video:rw $env{DEVNAME}"`. The node stays `root:fastrpc 0660` and gets `g:video:rw`.
- `/dev/udmabuf` is left as systemd sets it (`kvm` plus `uaccess`). Changing its group would take it away from kvm, and the system heap is libcamera's preferred provider anyway.
- **[?]** Not verified on the device: that the ACL appears (`getfacl /dev/dma_heap/system`) and that SoftISP is enabled for WirePlumber in botmain's linger session.

### WirePlumber

WirePlumber is 0.5.17. `scripts/monitors/v4l2/create-device.lua` applies `monitor.v4l2.rules` (`JsonUtils.match_rules_update_properties`) to the udev-monitor device properties before it creates the SPA device, and skips the device on `device.disabled`.

Read-only `pw-dump` on the laptop (gen 8): the 11 camss devices have `device.product.name = "Qualcomm Camera Subsystem"` and `device.bus-path = "platform-acb7000.isp"`. `api.v4l2.cap.driver = "qcom-camss"` shows up only on the created device, which confirms why the old rule never matched.

The new rule matches the product name, which doesn't depend on the board. The generated conf is:

```
monitor.v4l2.rules = [{"actions":{"update-props":{"device.disabled":true}},"matches":[{"device.product.name":"Qualcomm Camera Subsystem"}]}]
```

### Build

`nix build --impure --option extra-platforms aarch64-linux --no-link --print-out-paths .#nixosConfigurations.aspire14.config.system.build.toplevel`
- **Wall time: 1032 s (17 min 12 s)** for the build that rebuilt the kernel: linux-config, kernel and modules through ccache, then dtbs and etc. It ran on the shared host while other work was going on.
- The follow-up build that changed only the udev rule took 37 s.
- **ccache hit rate: not measured.** `/var/cache/ccache` is `root:nixbld 2770`, botmain is not in `nixbld` and sudo needs a password, so `ccache -s` reads nothing (it shows "0.0 GiB").
- Final toplevel: `/nix/store/bi30js2g8vs0bg2q445wz00h3g61y758-nixos-system-botsnap-26.11.20260920.44a9189`
- kernel: `/nix/store/k2dqwxgnidpls8h25ycq47s46r3sgsln-linux-aarch64-unknown-linux-gnu-7.3.3`
- modules: `/nix/store/jfki6m457f79fgzlfq4sbi9ra8l5wp41-linux-aarch64-unknown-linux-gnu-7.3.3-modules`
- DTB: `/nix/store/drfpdj5c95wm89z4781gm0mkb9khamyv-dtbs-filtered/qcom/x1p42100-acer-aspire-14-ai.dtb`

### Verification [V]

- **`qcom-camss.ko`:** I compared the compiled `vfe_src_pad_code` with the gen-8 module (`lcvqv316…-modules`). The only difference is the version range check of the RDI case: `sub w2,w0,#8; cmp w2,#0x8` (versions 8..16, ending at X1E80100 = 16) became `cmp w2,#0x9` (8..17). That now includes X1P42100 = 17 = 0x11, the "Unsupported HW version: 11" in the WARN (printed with `%x`).
- **DTB, `fdtget`:** `/soc@0/cci@ac16000/i2c-bus@1/camera@10` has `power-domains = <0x10b 5>`. Phandle 0x10b is `clock-controller@ade0000` (`qcom,x1p42100-camcc`), and 5 is `CAM_CC_TITAN_TOP_GDSC`, which `camcc-x1p42100.c` maps to `cam_cc_titan_top_gdsc`.
- `system_heap` is in the modules output and in `modules-load.d`. The udev rules and the WirePlumber conf are as above.

### Retest after deploy

Repeat test plan steps 3–6:
1. Check that the `vfe_src_pad_code` WARN is gone and that `media-ctl -p` shows `SGRBG10_1X10` on the RDI source pads.
2. `ls -l /dev/dma_heap/` and `getfacl /dev/dma_heap/system`.
3. `wpctl status` should list only the libcamera camera.
4. Late-probe test: `echo on > /sys/bus/i2c/devices/5-0010/power/control` with camss suspended should no longer give "mclk4 stuck off".
