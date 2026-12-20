# Runbook: capture the hibernate panic over the debug UART (uart21)

_For whoever picks up hibernate next. Everything here except the three jumper wires is ready._

## Why this is the remaining path

The hibernate fault happens after device suspend, so netconsole dies; pstore/ramoops does not
survive the (panicking) reset — a controlled `sysrq-trigger` panic produced no record either; and
the panel console is only readable to the camera if the resolution is lowered a lot (see
`notes/test-hibernate.md`). The laptop's own **geni debug UART is a real kernel console**
(`CONFIG_SERIAL_QCOM_GENI_CONSOLE=y`, `/dev/ttyMSM0` exists), so three wires make the panic
readable as text.

## Wiring (laptop debug header → ESP32 bridge)

| Laptop (uart21, `serial@894000`, QUP2 SE5) | Bridge | Notes |
|---|---|---|
| **TX = TLMM gpio86** | ESP32-S3 **RX = gpio18** (C3 RX = gpio20) | capture direction; the only wire strictly required |
| RX = TLMM gpio87 | S3 TX = gpio17 (C3 TX = gpio21) | only if you want to type into the console |
| **GND** | GND | **do not connect 3V3** — both boards are powered |

Baud 115200 8N1. Pin map source:  (`UARD = 894000`, gpio86 TX / gpio87 RX,
ACPI RX-wake GpioInt on physical gpio87).

The ESP32-S3's USB CDC (`ttyACM0`) **cannot** be a kernel console (CDC-ACM has no console
driver), but that is irrelevant here: we bridge the laptop's UART pins to TCP instead.

## Firmware

`firmware/uart-bridge/uart-bridge.ino` (written, **not yet flashed**):

- `Serial1.begin(115200, SERIAL_8N1, PIN_RX, PIN_TX)` with `PIN_RX=18 / PIN_TX=17` on S3
  (`20/21` on C3);
- TCP **:23** streams UART bytes both ways; TCP **:24** prints a status line;
- needs `firmware/uart-bridge/secrets.h` (copy from `firmware/esp-bridge/secrets.h`; both are
  gitignored).

Flash it with the Arduino CLI (same core as `tools/aspire-bridge-flash`):

```bash
cd ~/Desktop/projects/2026/snapdragon-nix
cp firmware/esp-bridge/secrets.h firmware/uart-bridge/secrets.h
export ARDUINO_DIRECTORIES_DATA=$PWD/.arduino/data \
       ARDUINO_DIRECTORIES_DOWNLOADS=$PWD/.arduino/dl \
       ARDUINO_DIRECTORIES_USER=$PWD/.arduino/user
nix shell nixpkgs#arduino-cli -c arduino-cli compile \
  --fqbn "esp32:esp32:esp32s3:USBMode=default,CDCOnBoot=cdc,FlashSize=8M,PartitionScheme=default_8MB" \
  --output-dir firmware/uart-bridge/build firmware/uart-bridge
# OTA (S3 default ArduinoOTA, UDP 3232) — needs OTA_PASS from secrets.h:
nix shell nixpkgs#arduino-cli -c arduino-cli upload -p 192.168.50.7 --protocol network \
  --fqbn "esp32:esp32:esp32s3:USBMode=default,CDCOnBoot=cdc,FlashSize=8M,PartitionScheme=default_8MB" \
  --input-dir firmware/uart-bridge/build firmware/uart-bridge
```

**Caveat:** the sketch does not include `ArduinoOTA`, so after flashing it can only be updated over
USB — add `ArduinoOTA` (hostname + `OTA_PASS`) before flashing if that matters. Flashing it also
replaces the keyboard/console bridge firmware; bring that back later with
`tools/aspire-bridge-flash` (S3 defaults to 192.168.50.7, OTA UDP 3232).

Verify the bridge alone: `printf 'hello\n' | nc -w1 192.168.50.7 23` (with a loopback jumper
RX18↔TX17 it should echo back).

## Laptop side

Boot the prepared variant:

```
aspire14-hibuart  →  /nix/store/r9shch0kjavzvg25bs78dha8y6clpjkc-nixos-system-botsnap-26.11.20260920.44a9189
kernel params: console=ttyMSM0,115200n8 ignore_loglevel no_console_suspend loglevel=8 earlycon
+ hibernate-test.nix (32 GiB swapfile, resume=/resume_offset=148625408) + lid-nowake DTB
```

It may have been pruned from the ESP; redeploy if needed:

```bash
R=/nix/store/r9shch0kjavzvg25bs78dha8y6clpjkc-nixos-system-botsnap-26.11.20260920.44a9189
nix copy --no-check-sigs --to ssh-ng://botmain@192.168.50.84 $R
ssh botmain@192.168.50.84 "sudo nix-env -p /nix/var/nix/profiles/system --set $R && \
  sudo $R/bin/switch-to-configuration boot"
ssh botmain@192.168.50.84 'sudo bootctl list | grep -E "Generation|id:" | head -2'
ssh botmain@192.168.50.84 'sudo bootctl set-oneshot <id>.conf && sync && sudo systemctl reboot'
```

Before hibernating, confirm the console is live and (re)create the swapfile if it is missing
(`fallocate -l 32G /swap/hibernate.swap && mkswap -L hibernatetest` — the extent offset stays
`148625408`; check `filefrag -v`).

## Capture

On the dev host, keep the connection open for the whole attempt (the bridge replays nothing):

```bash
nc 192.168.50.7 23 | tee /tmp/hib-uart.log
# second terminal:
ssh botmain@192.168.50.84 'sudo systemctl hibernate'
```

Expect: the tail of the boot log first (earlycon), then the hibernation marker lines
(`Test: entering swsusp_arch_suspend (skip_dev_pm=0)`, `Test: swsusp_arch_suspend returned …`, or a
panic/oops with a stack trace) — these are in patch 2627 but only printed in the `hib_skip_dev_pm`
variant; the plain `hibuart` variant prints the normal `PM: hibernation:` lines, which is what the
trace needs.

After the panic + `panic=10` reboot, the machine comes up on the **default** entry (gen 57, no
`resume=`), which is safe. Collect `/tmp/hib-uart.log` and attach it to
`notes/test-hibernate.md`.

## If the UART shows nothing

- Check `earlycon` output at boot: the UART must print boot messages immediately. No output = wrong
  pin mux / TX not connected / wrong pins (verify with `sudo cat /sys/kernel/debug/pinctrl/*/pinmux-pins | grep -A1 86`).
- The geni UART may need `qcom,geni-debug-uart` (it is in the A14 DT as `uart21`); if the console
  stays silent, try `console=ttyMSM0,115200` without `earlycon`, and confirm `dmesg | grep ttyMSM`.
