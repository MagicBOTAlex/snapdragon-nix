# Hibernate (S4) — panics inside the image phase; the trace needs a real console

> **Superseded 2026-12-04: hibernate works.** See `notes/hibernate-2026-12-04.md`. The resets
> described below were never traced to one panic; the later work found several causes that
> produce exactly this picture (coresight clock-warning storm, a watchdog left running, the image
> signature lost in the disk cache).

_2026-12-03, latest test on gen 58 (`aspire14-hibconsole`, kernel 7.3.3 + patch 2626 + patch 2627).
Hibernate variant: 32 GiB swapfile `/swap/hibernate.swap`, `resume=` partuuid
`e437d30d-3904-473f-a35e-ffa60e85adcd`, `resume_offset=148625408`, `/sys/power/disk = [shutdown]`,
`panic=10`._

## Read this first: two earlier conclusions were wrong

1. **`PM: hibernation: hibernation entry` is the FIRST message of `hibernate()`**
   (`kernel/power/hibernate.c:791`), printed before fs sync, the freezer, device suspend, image
   creation and `swsusp_write()`. Every earlier note that treated it as "the last thing before the
   crash" was anchoring on the wrong line; it only means "hibernation started".
2. **The machine does not power off — it panics and reboots itself.** `/proc/sys/kernel/panic` is
   `10`, and with the panel console kept alive (patch 2627, below) the screen filled with the
   console dump and the Acer POST logo appeared ~10 s later **without any power-button press**.
   Earlier notes say "powers off"; that was an inference from a failed ping plus a later servo
   press, not an observation.

## Where the failure actually is (from the sources)

- `pm_test` levels stop inside `create_image()` before the interesting code. `pm_test=core` jumps to
  `Power_up` *before* `swsusp_arch_suspend()` and `swsusp_write()` (`kernel/power/hibernate.c`,
  `create_image()`). So "freezer/devices/platform/core all pass" does **not** cover the image
  phase; the only untested code is exactly `swsusp_arch_suspend()` → `swsusp_save()` (the arm64
  page copy) and `swsusp_write()`.
- `arch/arm64/kernel/hibernate.c:swsusp_arch_suspend()` uses `__cpu_suspend_enter()` (save CPU
  state, install idmap) and then `swsusp_save()`. It does **not** call the PSCI suspend finisher,
  so "PSCI/deep-suspend kills Gunyah" is not the mechanism.
- The swap header page at the resume offset still reads `SWAPSPACE2SWAPSPACE2` — that is
  `struct swsusp_header` with `orig_sig` and `sig` both still the clean swap magic, i.e. **no image
  was ever written**. The offset/`dd` check is valid (the page is the swsusp header page).

## Panel-console experiment — patch 2627 (gen 58), the first real observation

`patches/2627-pm-hibernate-skip-device-pm-diagnostic.patch` adds `hib_skip_dev_pm` (core_param).
When set, `hibernation_snapshot()`/`create_image()` skip `console_suspend_all()`,
`dpm_suspend()`, `dpm_suspend_end()` and their resumes, and `pr_info` markers bracket
`swsusp_arch_suspend()` and `swsusp_write()`. Variant `aspire14-hibconsole` = hibernate-test +
lid-nowake DTB + `hib_skip_dev_pm=1 console=tty0 ignore_loglevel no_console_suspend loglevel=8
pm_debug_messages=1` (gen 58, `/nix/store/qw3hwz33qf6dklzi3vbj5cv22abvgas9-…`).

Result:

- With device PM skipped **the panel stayed alive and the console dump was visible** — so the old
  "panel goes black before any panic" was simply the display driver suspending, not the fault.
- The camera frames show: console dump (`/tmp/hc-6.jpg`), black (`hc-8`), Acer POST logo
  (`hc-10`), systemd-boot menu (`hc-12`). **Self-reboot, ~10 s after the dump = panic=10.**
- The text is ~3 px tall in the 1280×720 camera frame; ffmpeg lanczos+unsharp crops
  (`/tmp/f6-top.png`, `/tmp/f6-mid.png`, `/tmp/f6-bot.png`) are still not readable.

So the failing phase is now observable, but only at a resolution that cannot be read.

## pstore / ramoops — proven dead end (do not spend time here first)

- After the hibernate panic + reboot: `/sys/fs/pstore` empty.
- Controlled test: `echo c > /proc/sysrq-trigger` → kernel panic → machine rebooted (uptime 0) →
  `/sys/fs/pstore` **still empty**, and boot logs `ramoops: uncorrectable error in header`.
  A plain, known panic is therefore not recoverable either: DRAM is not preserved across the reset,
  or every record is rejected.
- The DT node has `ecc-size = <16>`. `ramoops.ecc=0` **cannot** override it: `fs/pstore/ram.c`
  only uses the module param in the legacy "module parameters" path (`ramoops_register_dummy()`,
  which needs `ramoops.mem_size`); with a DT node the DT value wins (`parse_u32("ecc-size")`,
  ram.c:693).
- The appended `dts/aspire14-ramoops-noecc.dtsi` (`&{/reserved-memory/ramoops@900000000} {
  /delete-property/ ecc-size; }`) did **not** take effect — the boot still logs `ecc: 16`.
  Dump the built DTB with `dtc` before trusting that fragment again.
- If someone still wants pstore: fix the DTB override, add `CONFIG_PSTORE_CONSOLE=y` (currently
  off; `CONFIG_PSTORE_DEFAULT_KMSG_BYTES=10240`), and keep `panic=10`. But the sysrq result makes
  this a low-probability path.

## Not the problem (verified)

- Swap: 32 GiB file active, `resume=`/`resume_offset=` accepted (`/sys/power/resume = 259:6`),
  systemd passes the suitability check, `pm_test` through `platform` returns cleanly.
- Netconsole: works for normal boot logs over the USB Ethernet (`enu2` → host 192.168.50.58:6666)
  but goes silent once devices suspend. With `hib_skip_dev_pm=1` it should in principle stay up —
  not yet tried with a listener attached (a cheap fallback if no UART).

## Historical attempts (kept for the record)

- `systemctl hibernate` on gen 46/47/53/54: no image, next boot cold, swap page `SWAPSPACE2`.
- `test_resume` (write image then restore, no power-off): same reset, same no-image result — the
  fault is in the write phase, not in resume.
- `aspire14-hibscreen` (no_console_suspend/console=tty0 without patch 2627): panel went black with
  the display driver before anything could print.
- `aspire14-hibdiag` (no-ECC ramoops DTB): no change (`ecc: 16`), see above.
- Netconsole during a real hibernate: silent after device suspend.

## Next steps, in order

1. **Wire the debug UART** (the definitive path): laptop UART TX = TLMM gpio86 → S3 RX (gpio18;
   C3 RX = gpio20), GND ↔ GND, **no 3V3**. Flash `firmware/uart-bridge`, boot
   `aspire14-hibuart` (`/nix/store/r9shch0kjavzvg25bs78dha8y6clpjkc-…`, `console=ttyMSM0,115200n8
   ignore_loglevel no_console_suspend loglevel=8 earlycon`), keep a TCP :23 client open, run
   `systemctl hibernate`, read the trace. `CONFIG_SERIAL_QCOM_GENI_CONSOLE=y` and `/dev/ttyMSM0`
   exist, so this will carry the panic. Runbook: `notes/hibernate-uart.md`.
2. **No-wiring fallback A (cheap, try first if the owner cannot wire):** gen 58 + a *lower console
   resolution* so the panic is legible to the 720p camera: add `video=1024x768` (or `800x600`) and
   `fbcon=font:VGA8x16` (only 8x8/8x16 fonts are built). At 800×600 the text is ~2.4× larger on the
   panel and becomes readable in a photo.
3. **No-wiring fallback B:** netconsole with `hib_skip_dev_pm=1` and a listener on
   `192.168.50.58:6666`; USB-Ethernet netpoll may work with devices up.
4. **Then patch the cause.** Leading hypothesis if the trace is an SError/firmware kill during
   `swsusp_save()`: the page copy reads physical pages that are mapped but protected (a carveout
   missing `no-map`, e.g. a DSP/GPU/secure range). Fix by reserving/excluding those ranges and
   retry. If it is an ordinary oops, patch that.
