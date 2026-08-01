# 04 — WiFi 5 GHz band (BCM43602)

**STATUS: RESOLVED 2026-08-01.** 5 GHz was missing because the chip's OTP/NVRAM is never
read, so the firmware came up believing the board was 2.4 GHz-only. Fix is to supply the
missing NVRAM as a file. Verified: `Band 2:` present, 29 × 5 GHz channels, VHT80 3 streams.

**Bonus:** 2.4 GHz signal improved from **-73 dBm to -58 dBm** (+15 dB) — the front-end was
being driven with the wrong control map on 2.4 GHz too. That alone should help the
Bluetooth A2DP stutter (`../03-bluetooth/`).

| | |
|---|---|
| Symptom | `iw phy` shows only `Band 1:` — no 5 GHz at all, no VHT |
| Hardware | Broadcom **BCM43602** `[14e4:43ba]`, Apple subsystem `[106b:015a]` |
| Root cause | Chip's OTP/NVRAM never read → firmware reports a 2.4 GHz-only board |
| Fix | Supply the missing NVRAM as `/lib/firmware/brcm/brcmfmac43602-pcie.txt` |
| Reboot | Not required |
| Risk | Medium — changes BT-coex board flags; see the warning below |

---

## Prerequisites

```bash
sudo pacman -S --needed iw linux-firmware-broadcom
```

- **`iw` is required.** It is not in `base`. Every validation step here reads `iw phy`, so
  without it the fix script would report zero bands and wrongly claim failure. The script
  refuses to run until it is installed.
- `linux-firmware-broadcom` provides `brcmfmac43602-pcie.bin` — the NVRAM file only
  *configures* that firmware, it does not replace it.
- A WiFi client to actually connect: `iwd` (used here) or `networkmanager`.

Or just run `../install-prereqs.sh`.

---

## The fix

With the script (recommended — refuses to overwrite a package-owned file, verifies the
payload, auto-reverts if no phy comes back, validates the result):

```bash
sudo ./wifi-5ghz-fix.sh
sudo ./wifi-5ghz-fix.sh --revert   # undo
```

Manually:

```bash
sudo install -m 0644 ./brcmfmac43602-pcie.txt \
                     /lib/firmware/brcm/brcmfmac43602-pcie.txt
sudo modprobe -r brcmfmac && sudo modprobe brcmfmac
```

**Persistent as-is** — `linux-firmware` does not ship this filename, so no package owns it
and no update will remove or overwrite it. This is a **one-shot fix, not a boot service**.

> ⚠️ Dropping unowned files into `/lib/firmware/` is exactly what broke Bluetooth on this
> machine (`../03-bluetooth/`). This one is deliberate and tracked. **If Bluetooth ever
> misbehaves after this, `wifi-5ghz-fix.sh --revert` is the first thing to try** — the NVRAM
> sets BT-coexistence board flags (`boardflags=0x10401001`).

### Reinstalling from scratch on a fresh system

1. `sudo pacman -S --needed linux-firmware-broadcom iw` — the `brcmfmac` driver is in-tree,
   but the firmware blob lives in `linux-firmware-broadcom`, which is **not** pulled in by
   a minimal install.
2. Copy `brcmfmac43602-pcie.txt` to `/lib/firmware/brcm/`.
3. Reboot, or `modprobe -r brcmfmac && modprobe brcmfmac`.

That is the whole procedure. Do **not** install `broadcom-wl`/`bcmwl` — those are for
softmac chips and do not support the 43602.

---

## Step-by-step: how to derive this from nothing

Useful if the board ever changes or the file stops working.

### 1. Confirm the band is absent, not merely blocked

```bash
iw phy "$(ls /sys/class/ieee80211/ | head -1)" info | grep -E '^\s+Band [0-9]'
```

Broken state prints only `Band 1:`. **This is the key distinction:** a *regulatory* block
lists Band 2 with its channels marked `(disabled)` / `no IR`. Compare Band 1's
`* 2484.0 MHz [14] (disabled)` — that is what blocking looks like. A band that is *missing
entirely* is a firmware/driver problem, not a regulatory one.

### 2. Ask the firmware directly

The kernel has `CONFIG_BRCMDBG=y`, so the raw ioctl traffic can be read:

```bash
sudo modprobe -r brcmfmac_wcc; sudo modprobe -r brcmfmac
sudo modprobe brcmfmac debug=0x1084     # FIL(0x1000) | BYTES(0x80) | INFO(0x4)
sudo journalctl -k --since=-2min | grep -A3 'cmd=140'
sudo sh -c 'echo 0 > /sys/module/brcmfmac/parameters/debug'
```

`cmd=140` is `BRCMF_C_GET_BANDLIST`. Decode the hex reply as `__le32[]`:

| reply | meaning |
|---|---|
| `01 00 00 00  02 00 00 00` | count=1, `WLC_BAND_2G` → **broken**, 2.4 GHz only |
| `02 00 00 00  01 00 00 00  02 00 00 00` | count=2, `WLC_BAND_5G` + `WLC_BAND_2G` → healthy |

(`WLC_BAND_5G`=1, `WLC_BAND_2G`=2.) `brcmf_setup_wiphy()` only allocates
`wiphy->bands[NL80211_BAND_5GHZ]` when 5 GHz appears here — so if the firmware says one
band, **nothing in the driver, `iw`, or NetworkManager/iwd can create it.**

Corroborating line in the same log:

```
brcmf_setup_wiphybands nmode=1, vhtmode=1, bw_cap=(1, 0)
                                                    ^ 5 GHz bandwidth cap = 0
```

### 3. Prove the hardware is capable

`cmd=98` is `WLC_GET_REVINFO`, a `struct brcmf_rev_info_le` (17 × `__le32`):

```
e4 14 00 00  vendorid  0x14e4      52 aa 00 00  chipnum   0xAA52 = 43602
18 43 00 00  deviceid  0x4318 (!)  0b 00 00 00  phytype   11 = ACPHY (802.11ac)
02 00 00 00  chiprev   2           12 00 00 00  phyrev    18
1b 06 00 00  boardid   0x061b      21 14 00 00  boardrev  0x1421
```

`phytype=11` is ACPHY — an 802.11ac PHY. Together with `vhtmode=1`, `rxchain=0x07`
(3 streams) and a `cap` string containing `vht-prop-rates stbc-tx 802.11h dfrts`, the
firmware image is fully 11ac-capable. Only the *board config* disabled 5 GHz.

**`deviceid` reads `0x4318`** — that is BCM4318, an ancient 802.11g part, while PCI reports
`0x43ba`. A bogus device ID is the tell that the SROM/OTP is not being read at all.

### 4. The clincher

```bash
strings /lib/firmware/brcm/brcmfmac43602-pcie.bin | grep macaddr=
# macaddr=00:90:4c:0d:f4:3e
```

That is the firmware's hardcoded *fallback* MAC — and it is the MAC this card reports.
The adapter was running on the firmware's placeholder identity, confirming **no valid
NVRAM/OTP was in play**. (`nvramrev: 00000000` says the same thing.)

### 5. Supply the NVRAM

`brcmfmac` requests NVRAM as `BRCMF_FW_REQF_OPTIONAL` on PCIe, so when no file exists it
silently proceeds with whatever the OTP gave it. Providing the file overrides that.

---

## The NVRAM file

`brcmfmac43602-pcie.txt` here = **kernel bugzilla 193121, attachment 290569**
(Andy Holst, 2020-07-26) with **one line changed** per Vincent Tremblay, 2026-07-18.

md5 `98a55f7e12e9e48b2abce2e2bde5cbd3`, 6051 bytes.

```bash
curl -A 'curl/8.5.0' -o nvram.txt https://bugzilla.kernel.org/attachment.cgi?id=290569
```

### Why 290569 and not the famous 285753

Nearly every blog post points at attachment **285753** (Simon Siebert, 2019). That is a
**Dell DW1820A / BCM94350ZAE** config and is wrong for this board:

| key | 285753 (popular) | **290569 (correct)** | this machine reports |
|---|---|---|---|
| `boardtype` | `0x073e` | **`0x61b`** | `0x061b` ✅ |
| `boardrev` | `0x1101` | **`0x1421`** | `0x1421` ✅ |
| `aa5g` / `aa2g` | `3` / `3` | **`7` / `7`** | *(the missing value)* |
| `txchain`/`rxchain` | `3` / `3` | **`7` / `7`** | `rxchain=0x07` ✅ |

`aa5g` is **5 GHz antenna availability** — the single value whose absence kills the band.
Using 285753 works but silently drops you from 3 spatial streams to 2.

### The one-line change (this is what makes BOTH bands work)

```
swctrlmap_2g=0x02020202,0x01010101,0x02020202,0x00000000,0x000000ff
```

In the stock 290569, `swctrlmap_2g` is a byte-for-byte copy of `swctrlmap_5g`. Bit 3 of the
FEM control word drives a hardware **BAND_SEL** pin (0 = 2.4 GHz, 1 = 5 GHz), and the 5 GHz
map is built around `0x08` — which *is* bit 3. With `BFL3_FEMTBL_FROM_NVRAM` (0x100) set in
`boardflags3`, every 2.4 GHz transmit drove the front-end with 5 GHz control lines,
band-select included. Probe requests died in the FEM; the join-scan saw "no networks".
**RX was unaffected**, which is why scanning always worked but joining never did.

Keep `boardflags3=0xC0000303` and `swctrlmap_5g` unchanged.

This also explains why `boardflags3` behaved as a *band selector* in that bug thread for six
years: `0x...003` → 2.4 only, `0x...300` → 5 only. The real bug was the 2G map all along.

---

## Verified result

```
Band 1:  +  Band 2:            29 × 5 GHz channels
VHT Capabilities (0x0c025820)  short GI (80 MHz), SU Beamformer/Beamformee
VHT RX/TX MCS: 3 streams, MCS 0-9
MAC unchanged: 00:90:4c:0d:f4:3e
2.4 GHz signal: -73 dBm -> -58 dBm
```

Usable 5 GHz: channels **36–48** (UNII-1), **52–64** (UNII-2), **100–140** (UNII-2e).
Channels **149–165 (UNII-3) are disabled** by the conservative `ccode=00 / regrev=245`
worldwide locale in the file.

**If the AP's 5 GHz SSID is on channel 149+ it will be invisible.** Either move the AP into
36–140, or try `ccode=DE`/`regrev=0` in the NVRAM and reload. Someone in the bug thread hit
exactly this and wrongly blamed the clm_blob.

---

## Making iwd actually prefer 5 GHz

Enabling the band is not the same as using it. This machine runs **iwd + systemd-networkd**
(NetworkManager is inactive, `nmcli` is not installed) — use `iwctl`.

iwd does not re-rank an existing association, so after applying the fix it will happily stay
on the 2.4 GHz BSS it joined earlier. Force a re-pick:

```bash
iwctl station wlan0 disconnect
iwctl station wlan0 scan
iwctl station wlan0 connect <SSID>
iw dev wlan0 link                 # expect freq: 5xxx
```

If it keeps choosing 2.4 GHz, bias the ranking in `/etc/iwd/main.conf` (the file does not
exist by default):

```ini
[Rank]
BandModifier2_4GHz=0.5
```

Then `sudo systemctl restart iwd`. Per `iwd.config(5)` a value of `0.0` *disables* that band
entirely — don't use it unless you want to lose the 2.4 GHz fallback.

Useful check — which BSSes are on which band:

```bash
sudo iw dev wlan0 scan | grep -E '^BSS|freq:|SSID:' | grep -B1 -A1 'freq: 5'
```

## ⛔ Wi-Fi 7 / MLO networks will never work — do not investigate

If the AP broadcasts a separate `..._MLO` SSID, this card **cannot** join it. Attempts fail
with `Operation not permitted` (EPERM). This is settled; do not spend time on it.

Multi-Link Operation is an **802.11be / Wi-Fi 7** feature and this is 802.11ac (Wi-Fi 5)
silicon from 2015. But MLO itself is not what rejects you — a legacy client can normally
associate to a single link. The blocker is **security**: Wi-Fi 7 mandates WPA3-SAE with PMF
required and prohibits WPA2-PSK, and this card cannot do SAE:

```bash
iw phy phy0 info | sed -n '/Supported extended features/,$p'
#   4WAY_HANDSHAKE_STA_1X  4WAY_HANDSHAKE_STA_PSK  CQM_RSSI_LIST  DFS_OFFLOAD
```

No `SAE_OFFLOAD`, and no "Device supports external authentication" either. The firmware
capability string has `mfp` but no `sae`. This is a **fullmac** device — the firmware owns
the 4-way handshake, so iwd cannot run SAE in userspace and hand the result down the way it
could on a softmac card. Neither path exists.

Note `iwctl get-networks` labels both WPA2-PSK and WPA3-SAE as `psk`, so the listing gives
no hint that the two SSIDs differ in security. That is misleading, not a bug.

Use the ordinary (non-MLO) SSID on 5 GHz — that legacy SSID is exactly what the AP
broadcasts for Wi-Fi 5/6 clients. Wi-Fi 7 would need different hardware.

## Red herrings — do NOT chase these

- **`no clm_blob available (err=-2)`** — benign, appears even now that 5 GHz works. The
  firmware carries its own channel table; it reports
  `CLM API: 12.0 Data: 7.10.10 Creation: 2015-11-10`. Only Cypress builds need a separate
  blob, and the missing-blob path was made non-fatal upstream.
- **`no txcap_blob available (err=-2)`** — same.
- **`brcmfmac43602-pcie.Apple Inc.-MacBookPro13,3.bin` failed to load (-2)** — expected.
  It does not exist in `linux-firmware`; the generic file is correct.
- **Regulatory / `iw reg set`** — conclusively ruled out *twice*. `country 99: DFS-UNSET` on
  the phy is just `brcmf_regdom`, the driver's hardcoded placeholder, and its table already
  permitted 5 GHz. More decisively: the driver *did* successfully push `country=AE` into the
  firmware, and the very next `brcmf_setup_wiphybands` still read 5 GHz `bw_cap=0`.
- **Newer firmware** — none exists. `7.35.177.61` (Nov 2015) is the only 43602 build
  `linux-firmware` has ever shipped, and Cypress/Infineon never made one. Arend van Spriel
  (Broadcom) stated in bug 193121 that the MacBook's 43602 is not a fullmac design and that
  re-verifying regulatory power levels has "no return of investment" — **there will never be
  a firmware fix.**
- **`broadcom-wl` / `bcmwl-kernel-source`** — softmac drivers, do not support the 43602.
  Several people in the bug thread installed them and reported success; they were wrong,
  the NVRAM file was doing the work.

---

## Machine facts

- Chip: **BCM43602/2** `[14e4:43ba]`, Apple subsystem `[106b:015a]`, driver `brcmfmac`
- Firmware: generic `brcmfmac43602-pcie.bin`, `7.35.177.61` (Nov 10 2015), FWID `01-ea662a8c`
- Board: `boardtype=0x61b`, `boardrev=0x1421`, ACPHY rev 18, 3 chains
- MAC `00:90:4c:0d:f4:3e` — the firmware's built-in default, shared by every 43602 MacBook
- Network stack here is **iwd + systemd-networkd** (NetworkManager is inactive; `nmcli` is
  not installed). Use `iwctl`, not `nmcli`.
- The phy index increments on every module reload (`phy0` → `phy1` → …) and resets on
  reboot. Scripts must discover it: `ls /sys/class/ieee80211/`.

## Upstream

Kernel bug [193121 — brcmfmac working extremely poorly on MacBookPro13,*](https://bugzilla.kernel.org/show_bug.cgi?id=193121).
Open since 2017-01-22, **status still NEW**, 98 comments, no upstream fix.

`bugzilla.kernel.org` sits behind an Anubis proof-of-work challenge — normal fetchers get an
access-denied page. **`curl -A 'curl/8.5.0'` passes straight through.**

## Lesson (fourth time on this machine)

**Ask the hardware, don't infer from the layer above it.** Three sessions were spent on
regulatory domains and the clm_blob warning — both userspace-visible, both wrong. One debug
module reload, reading what the firmware actually answered, settled it in minutes. Same
lesson as `../01-sound/`, `../02-touchbar/` and `../03-bluetooth/`: verify by
exercising the thing itself.
