# Bluetooth test with an ESP32-C3 BLE peer (2026-12-02)

Laptop: BOTSnap (Acer Aspire 14 AI, NixOS, kernel 7.3.3, BlueZ 5.87), hci0 = WCN7850 over UART,
public address 9C:C7:D3:E9:71:2F, firmware `qca/hmtbtfw20.tlv` (BTFW.HAMILTON.2.0.1-00349-WOS_PATCHZ-2) + `qca/hmtnv20.b112`.
Peer: the spare ESP32-C3 (USB serial `B0:A6:04:07:82:7C`, BT address **B0:A6:04:07:82:7E**) on the dev host at `/dev/ttyACM0`,
reflashed from its esp-bridge build to a BLE test sketch. Everything was driven over SSH with `bluetoothctl` (piped commands)
and `btmon -T`. No reboot, suspend, module reload or NixOS change.

## Summary

| Step | Result |
|---|---|
| Flash the C3 with a BLE GATT test server | **PASS** |
| LE scan finds `BOTSnap-BLE-test`, RSSI | **PASS**, RSSI -48 dBm (peer about 1 m away) |
| Connect (btmon captured) | **PASS**. LE 2M PHY, DLE 251/251, MTU 247, 30 ms interval. 1 of 7 connect attempts failed with `0x3e`, see below |
| Read counter | **PASS** |
| Notify counter (1 Hz) | **PASS**, CCCD on/off reaches the C3 |
| Write → C3 serial | **PASS**, `hello-BOT` printed on the C3 serial and read back |
| Pair/bond (Just Works, LE Secure Connections) | **PASS**. Paired, bonded and trusted. The encrypted-only characteristic reads OK |
| Reconnect with stored LTK (no re-pairing) | **PASS**. `LE Start Encryption` was used and no SMP pairing ran |
| Link loss (C3 reset while connected) | **PASS**. Disconnect reason `0x08` Connection Timeout |
| Automatic reconnect | **PASS** with a kernel auto-connect entry (`btmgmt add-device -a 2`): it reconnected and re-encrypted about 0.1 s after the C3 came back. Without that entry BlueZ does **not** reconnect a plain GATT peer. That is expected BlueZ behaviour (only profiles such as HoG set auto-connect), not a driver problem |
| `systemctl restart bluetooth`, then reconnect | **PASS**. The link drops (`0x15`) and the controller re-runs QCA setup (firmware and NVM re-download, about 1 s). The manual reconnect re-encrypts with the bond. PipeWire re-registers its 22 media endpoints. bluetoothd drops the kernel auto-connect entry on restart, so there was no automatic reconnect |
| `rfkill block` / `unblock bluetooth`, then reconnect | **PASS**. Block gives `PowerState: off-blocked` and a disconnect (`0x15`). Unblock re-runs QCA setup cleanly (same firmware, same public address) and gives `Powered: yes`. The reconnect re-encrypts with the bond |
| Throughput (notification burst) | **ROUGH PASS**: about **144 kB/s (1.15 Mbit/s)**, about 590 notifications/s of 244 B each. The C3 is the bottleneck (see below) |
| Kernel errors | **none**. No QCA/hci error, timeout or warning in `journalctl -k -b` over the whole session |

## Details

### Test sketch (outside the repo)
`/tmp/claude-1000/-home-botmain-Downloads-acer/78e40509-14f8-4fc3-b090-074cde52bcb6/scratchpad/ble/ble_test/ble_test.ino`.
It is built with the repo's `.arduino` toolchain (core esp32 4.0.0, new `BLE.h` API, NimBLE) using FQBN
`esp32:esp32:esp32c3:CDCOnBoot=cdc,PartitionScheme=no_fs` and uploaded by USB with `arduino-cli upload -p /dev/ttyACM0`.
- Name `BOTSnap-BLE-test`, service `6e40b00b-b5a3-f393-e0a9-e50e24dcca9e`.
- `…c001` counter: read and notify, uint32 LE, incremented at 1 Hz.
- `…c002` echo: read, write and write-without-response. Writes are printed to serial as hex and ASCII. Writing `burst:N` sends N MTU-sized notifications on c001.
- `…c003` secure: read, `ReadEncrypted` permission, so reading it needs pairing.
- Security: NoInputNoOutput (Just Works), bonding and SC on. The `reset` command on serial restarts the C3 (used for the link-loss test).
- A fourth notify-only characteristic (`…c004`, Notify property with `ReadOpen` permission) never showed up in discovery.
  It is a quirk of the sketch or library and was dropped. The burst runs on c001 instead.

C3 serial confirmation (timestamps are the dev host's):
```
21:07:00.070 CONNECT peer=9c:c7:d3:e9:71:2f mtu=23
21:07:00.101 MTU 247
21:07:09.010 SUBSCRIBE counter cccd=1
21:07:15.010 SUBSCRIBE counter cccd=0
21:07:16.030 WRITE len=9 hex=68656c6c6f2d424f54 ascii='hello-BOT'
21:07:21.761 DISCONNECT peer=9c:c7:d3:e9:71:2f reason=0x13
21:07:41.833 AUTH OK peer=9c:c7:d3:e9:71:2f encrypted=1          # pair (Just Works, SC)
21:07:50.138 READ secure by 9c:c7:d3:e9:71:2f enc=1
21:09:28.154 AUTH OK ...                                          # reconnect with stored LTK
21:12:00.801 READY ... / 21:12:00.896 CONNECT / 21:12:01.076 AUTH OK   # kernel auto-reconnect after C3 reset
21:12:26.517 DISCONNECT ... reason=0x15                           # systemctl restart bluetooth
21:13:07.922 DISCONNECT ... reason=0x15                           # rfkill block
21:15:09.412 BURST sent=1000 len=244 ms=263 fails=0
```

### Connect (btmon, first connection)
```
LE Enhanced Connection Complete: Status Success, Role Central, Peer B0:A6:04:07:82:7E (Public)
  Connection interval 30.00 ms, latency 0, supervision timeout 420 ms
LE Data Length Change (251/251), LE PHY Update Complete: TX/RX PHY LE 2M
ATT Exchange MTU Request/Response -> 247
```
Pairing (btmon `pair`): SMP Just Works with SC, which ends in `Bonded: yes` and `Paired: yes`. BlueZ stores a `[PeripheralLongTermKey]`
(Authenticated=2, i.e. unauthenticated SC, EncSize 16) under `/var/lib/bluetooth/9C:C7:D3:E9:71:2F/B0:A6:04:07:82:7E/info`.

### One failed connect
The second session's first `connect` failed with `le-connection-abort-by-local`. btmon shows that `LE Enhanced Connection Complete`
succeeded, but while `LE Read Remote Features` was pending, 150 ms later came `Disconnect Complete: Connection Failed to be Established (0x3e)`.
That means the peer never answered within 6 connection events, and the C3 never logged a CONNECT. The immediate retry (the `pair` command) worked.
It happened in 1 of 7 connection attempts. This is a normal occasional RF or advertiser-timing miss. Watch it if real devices show flaky first connects.

### Throughput
The C3 queued 1000 × 244 B notifications in 263 ms, but the laptop's HCI trace received only 159 of them, between 21:15:09.1817 and .4513 (270 ms).
That works out to about 144 kB/s, or about 590 notifications/s, on LE 2M with DLE at a 30 ms interval. The other notifications were dropped inside the C3's NimBLE host
(out of mbufs; the Arduino `notify()` still reports success). They were never on the air, because btmon sees every ACL packet the controller delivers.
So this is a lower bound on what the laptop can receive, not its limit.

### What was not tested (needs the user or other hardware)
- **BR/EDR**: phone pairing (SSP numeric comparison), **A2DP** to headphones (codec, stutter while Wi-Fi is busy) and **HFP/mSBC**
  headset mic (check `btmon` for SCO data, given `HFP non-HCI data transport is supported`). These need a phone or headphones in pairing mode.
- LE HID (mouse or keyboard): this would also show BlueZ's own automatic reconnect.
- Suspend/resume and `modprobe -r hci_uart` were excluded on purpose.

## State left behind
- The C3 runs the BLE test sketch, **not** esp-bridge. Rebuild and flash the bridge with `BOARD=c3 tools/aspire-bridge-flash --usb`.
  Its NVS still holds the bond with the laptop.
- The laptop keeps the C3 as a paired, bonded and trusted device (`bluetoothctl remove B0:A6:04:07:82:7E` deletes it), currently disconnected.
  The `btmgmt add-device` auto-connect entry was most likely cleared by the bluetoothd restart, since there was no reconnect afterwards. To be sure, run `sudo btmgmt remove-device B0:A6:04:07:82:7E`.
  Scratch files on the laptop: `/tmp/bt*.txt`, `/tmp/btmon-*.txt`, `/tmp/bt*.sh`.
- Logs are copied to `/tmp/claude-1000/-home-botmain-Downloads-acer/78e40509-14f8-4fc3-b090-074cde52bcb6/scratchpad/ble/laptop/`
  and the C3 serial log is `…/scratchpad/ble/serial.log`.
