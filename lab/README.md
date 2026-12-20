# lab

The bring-up workshop for the Acer Aspire 14 AI: what was measured and tried
while getting each part of the platform working. Nothing here is needed to
use the flake at the repository root.

```
notes/      test reports and design notes, one per experiment
            (suspend, hibernate, VRR, mics, NPU, kernel trim, power, ...)
tools/      helpers for the test bench. `bench` is the entry point (hibernate
            and sleep cycles with netconsole, camera frames and a device
            check, deploy, test boot entries); `laptop/` holds the scripts it
            pushes to the laptop (device check, register dumps, INTF frame
            rate, webcam, video-decode check); `hib-video` records the
            README demo; `update` moves the kernel or nixpkgs pin, dry-runs
            the patches and builds the flake checks. Also: power-button servo, serial console, power
            sampling, VRR/vblank measurement, kernel-trim scripts, NPU
            benchmark scripts
firmware/   ESP32 sketches for the test bench: power-button servo,
            serial/UART bridge. Each needs a local secrets.h (Wi-Fi, OTA
            password); those are gitignored.
```

The notes are working documents: dates, generation numbers and store paths
refer to the laptop at the time they were written. Paths like
`/tmp/claude-1000/...` point to scratch data that was never part of the repo.
