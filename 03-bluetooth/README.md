# 03 — Bluetooth (BCM20703A2 over UART)

**Status: RESOLVED.** Verified by scanning and resolving 30+ nearby devices.

| | |
|---|---|
| Symptom | `bluetoothctl`: `No default controller available` |
| Hardware | Broadcom **BCM20703A2**, UART-attached (**not** USB), `hci_uart_bcm` |
| Root cause | A stray, manually-installed `/lib/firmware/brcm/BCM.hcd` |
| Fix | Delete it. This chip needs no patch file at all. |
| Reboot | Not required |
| Risk | Very low, fully reversible |

---

## Prerequisites

```bash
sudo pacman -S --needed bluez bluez-utils kmod linux-firmware-broadcom
sudo systemctl enable --now bluetooth
```

- `bluez` — the daemon; `bluez-utils` — `bluetoothctl`, `btmgmt`, `btmon`
- `linux-firmware-broadcom` — the driver is in-tree, but keep firmware consistent with the
  WiFi fix, which needs it
- Note `hciconfig` no longer ships in `bluez-utils`

Or just run `../install-prereqs.sh`.

---

## Quick version

```bash
sudo ./bluetooth-fix.sh
sudo ./bluetooth-fix.sh --revert   # puts the bad file back
```

Manual equivalent:

```bash
sudo mv /lib/firmware/brcm/BCM.hcd /lib/firmware/brcm/BCM.hcd.disabled
sudo modprobe -r hci_uart && sudo modprobe hci_uart
```

**Persistent as-is** — no package owns that file, so no update restores it. One-shot fix,
not a boot service. `bluetooth.service` was already enabled and working.

---

## The problem

No Bluetooth at all, yet **everything except the firmware step was already healthy** —
which is exactly what made it confusing, and what eventually narrowed it down:

- `bluetooth.service` active, `bluetoothd` running
- `rfkill`: `hci0` present, neither soft- nor hard-blocked
- `hci_uart`, `btbcm`, `bluetooth` modules loaded
- serdev bound correctly: `serial1-0 -> hci_uart_bcm`
- **the chip talked back** — the driver read its ID, version and features, so UART
  communication was fundamentally fine

Setup aborted here:

```
Bluetooth: hci0: BCM 'brcm/BCM.hcd' Patch
Bluetooth: hci0: BCM: Patch command fc4c failed (-16)
Bluetooth: hci0: BCM: Patch failed (-16)
```

## Root cause

```
-rw-r--r-- 1 root root 54734 /lib/firmware/brcm/BCM.hcd   md5 9911d6777367cdd3afcd4fba16c318d8

$ pacman -Qo /lib/firmware/brcm/BCM.hcd
error: No package owns /lib/firmware/brcm/BCM.hcd
```

Two things gave it away:

1. **No package owned it** — placed there manually at some point, presumably by a
   Bluetooth guide followed earlier.
2. **It was uncompressed**, while every genuine `linux-firmware` file beside it is `.zst`.

`brcm/BCM.hcd` is the driver's *generic last-resort* firmware name. The driver loaded this
unknown file, the chip rejected it with `-16` (`EBUSY`), and setup aborted.

**This chip needs no patch file at all.** With the file gone the driver logs
`firmware Patch file not found` and proceeds straight to a working controller:

```
Bluetooth: hci0: BCM: firmware Patch file not found, tried: 'brcm/BCM.hcd'
Bluetooth: MGMT ver 1.23
Bluetooth: RFCOMM TTY layer initialized
```

---

## Reinstalling from scratch

There is nothing to install. `linux-firmware-broadcom`, `bluez` and `bluez-utils` are all
you need, and the kernel driver is in-tree. The **only** action is: *do not place a
`BCM.hcd` in `/lib/firmware/brcm/`.* If a guide tells you to, that guide is what breaks
Bluetooth on this machine.

---

## Validation

```bash
bluetoothctl list          # Controller AA:BB:CC:DD:EE:FF <hostname> [default]
bluetoothctl show          # Powered: yes, PowerState: on
bluetoothctl --timeout 15 scan on
```

A working state shows `Powered: yes` plus the full profile list — A2DP Sink/Source,
Handsfree Audio Gateway, AVRCP, GATT.

**Then actually scan.** `hci0` was present in `rfkill` and sysfs the entire time it was
broken, and `Powered: yes` alone would not have proven anything either. Resolving real
nearby devices is the test.

---

## Red herrings — do NOT chase

Both appear on every boot, including now that Bluetooth works:

- **`BCM: failed to write update baudrate (-16)` / `Failed to set baudrate`** — benign on
  this hardware; the UART does not need its rate changed. Confirmed by
  [roadrunner2's MBP13,3 notes](https://gist.github.com/roadrunner2/1289542a748d9a104e7baec6a92f9cd7?permalink_comment_id=2656931).
- **`Unexpected ACPI gpio_int_idx: -1` / `Unexpected number of ACPI GPIOs: 0` /
  `No reset resource`** — Apple describes these GPIOs through custom ACPI methods rather
  than direct pins. Handled since kernel 4.16.

An earlier boot on `7.1.4-arch1-1` failed with **`-110` (ETIMEDOUT)** at the same point
rather than `-16` (EBUSY). Same failure, different code — do not treat the exact errno as
diagnostic.

Also unrelated despite appearances: WiFi logs a *missing* Mac-specific firmware
(`brcmfmac43602-pcie.Apple Inc.-MacBookPro13,3.bin`, `-2` = ENOENT) yet works via fallback.
Same vendor, different subsystem — do not conflate them. See `../04-wifi-5ghz/`.

---

## Related: choppy A2DP audio

Bluetooth headphones connect and play, but audio stutters and then "speeds up" to catch up
— the signature of a **buffer underrun**, not a codec or pairing problem:

```
wireplumber: spa.bluez5: Failure in Bluetooth audio transport .../sep5/fd0
pipewire:    bluez_output.<HEADPHONE_MAC>.1-70  running -> error
```

**Prime suspect: 2.4 GHz coexistence.** WiFi and Bluetooth share an antenna module on this
machine. WiFi was on channel 3 (2422 MHz), inside Bluetooth's 2402–2480 MHz, at a weak
**-73 dBm** — and weak signal means far more retransmissions, which is what actually
saturates the shared airtime.

Decisive test (this machine runs **iwd**, not NetworkManager — `nmcli` is not installed):

```bash
sudo rfkill block wifi
# play Bluetooth audio for a minute
sudo rfkill unblock wifi
```

Clean audio with WiFi off ⇒ coexistence confirmed ⇒ **move WiFi to 5 GHz.**

### ✅ Resolved — WiFi is now on 5 GHz

`../04-wifi-5ghz/` was written for exactly this problem and now works: the machine
associates on **5220 MHz (ch44) at 400 Mbit/s**, verified across a reboot. WiFi no longer
transmits in Bluetooth's 2402–2480 MHz band at all, so the shared antenna module is no
longer contended.

If A2DP audio is still choppy with WiFi on 5 GHz, the coexistence theory is disproven and
the remaining suspects are the PipeWire/WirePlumber buffer settings or the headset itself —
**not** the radio. Retest before investigating further.

---

## Machine facts

- Chip **BCM20703A2**, UART-attached, `serial1-0`, driver `hci_uart_bcm`
- Identifies as `Generic UART UHE Apple 40MHz wlcsp_x100`, `BCM (001.002.109) build 0229`,
  chip id 126
- Controller MAC is burned into the chip; `bluetoothctl list` shows yours
- `linux-firmware-broadcom` is installed and was never the problem
- `hciconfig` no longer ships in `bluez-utils`; use `bluetoothctl`, `btmgmt`, `btmon`
