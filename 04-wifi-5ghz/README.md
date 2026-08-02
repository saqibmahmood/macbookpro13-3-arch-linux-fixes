# 04 — WiFi 5 GHz band (BCM43602)

**STATUS: RESOLVED 2026-08-01.** Associates on 5 GHz at **240–400 Mbit/s** (VHT80, 3 streams).

**The NVRAM file alone is necessary but NOT sufficient.** It creates the 5 GHz band; it does
not make the band reachable. Three things are required on the laptop and two on the AP — all
five are listed below. An earlier version of this document claimed 5 GHz worked on the
strength of `Band 2:` appearing in `iw phy`. It did not; the band existed but never carried
traffic. Band presence is not association.

| | |
|---|---|
| Symptom | `iw phy` shows only `Band 1:` — no 5 GHz at all, no VHT |
| Hardware | Broadcom **BCM43602** `[14e4:43ba]`, Apple subsystem `[106b:015a]` |
| Root cause | (1) OTP/NVRAM never read → no Band 2, **and** (2) regulatory domain leaves every 5 GHz channel `(disabled)` |
| Fix | NVRAM override **+** regdomain **+** iwd band ranking — plus AP ≤80 MHz on a non-DFS channel |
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

```bash
sudo ./wifi-5ghz-fix.sh --check    # report all three parts independently
REGDOM=US sudo ./wifi-5ghz-fix.sh  # use a different regulatory domain
```

Manually — **all three steps**, none is optional:

```bash
# 1. the band
sudo install -m 0644 ./brcmfmac43602-pcie.txt /lib/firmware/brcm/brcmfmac43602-pcie.txt
# 2. make it usable
sudo sed -i 's/^WIRELESS_REGDOM=.*/WIRELESS_REGDOM="DE"/' /etc/conf.d/wireless-regdom
# 3. make iwd choose it
printf '[Rank]\nBandModifier5GHz=10.0\nBandModifier2_4GHz=0.05\n' | sudo tee /etc/iwd/main.conf
sudo modprobe -r brcmfmac && sudo modprobe brcmfmac && sudo systemctl restart iwd
```

**Survives reboot.** No package owns the NVRAM filename; the regdomain is applied by
`/usr/lib/udev/rules.d/85-regulatory.rules`; the iwd config lives in `/etc`. Not a boot
service — nothing to enable.

> ⚠️ Dropping unowned files into `/lib/firmware/` is exactly what broke Bluetooth on this
> machine (`../03-bluetooth/`). This one is deliberate and tracked. **If Bluetooth ever
> misbehaves after this, `wifi-5ghz-fix.sh --revert` is the first thing to try** — the NVRAM
> sets BT-coexistence board flags (`boardflags=0x10401001`).

## The three parts, and why the NVRAM alone is not enough

### 1. NVRAM override — creates the band

Without `/lib/firmware/brcm/brcmfmac43602-pcie.txt` the firmware answers
`BRCMF_C_GET_BANDLIST` with `count=1, WLC_BAND_2G`, so `brcmf_setup_wiphy()` never allocates
`wiphy->bands[NL80211_BAND_5GHZ]`. No Band 2 exists at all. Full derivation below.

### 2. Regulatory domain — makes the band usable ⚠️ **this is the part everyone misses**

With `ccode=00` / `regrev=245` in the NVRAM, the firmware's CLM has no usable `AE` locale:

```
domain AE : * 5220.0 MHz [44] (disabled)
domain DE : * 5220.0 MHz [44] (20.0 dBm)     <- same card, same moment, disconnected
```

An associated AP's country IE **also** sets the domain. This machine's AP advertises
`Country: DE`, so 5 GHz was enabled *only while already associated to the 2.4 GHz radio* —
and disconnecting in order to change bands reverted the domain to `AE` and disabled the band
again. A chicken-and-egg that no amount of NVRAM tuning can solve, and which silently
invalidates any test that disconnects first.

Symptom to recognise: `iwd: Received error during CMD_TRIGGER_SCAN: Invalid argument (22)` —
that is the driver rejecting a scan of frequencies it currently considers disabled.

Fix: pin the domain so 5 GHz is available *before* association.

```bash
sudo sed -i 's/^WIRELESS_REGDOM=.*/WIRELESS_REGDOM="DE"/' /etc/conf.d/wireless-regdom
```

Applied at boot by `/usr/lib/udev/rules.d/85-regulatory.rules`. Use `REGDOM=US ./wifi-5ghz-fix.sh`
to choose another. Channel 44 is permitted under `AE`, `DE`, `US` and `GB`; only the power
ceiling differs (17 dBm under AE, 23 under DE). Setting `ccode=AE` in the NVRAM instead of
changing the system domain is untested — see `variants/` in the session notes.

### 3. iwd band ranking — makes iwd choose 5 GHz

iwd **ignores** `BandModifier2_4GHz=0.0` band-disabling on this driver — it stays on 2.4 GHz
via the `autoconnect_quick` path — but it honours ranking:

```ini
# /etc/iwd/main.conf
[Rank]
BandModifier5GHz=10.0
BandModifier2_4GHz=0.05
```

## Required on the ACCESS POINT

Neither is optional, and no client-side change substitutes for them.

| Setting | Requirement | Why |
|---|---|---|
| 5 GHz width | **≤ 80 MHz** | the card reports `Supported Channel Width: neither 160 nor 80+80`. A 160 MHz AP is unjoinable, and a 160 MHz block anchored at ch44 also spans DFS channels 52–64. |
| 5 GHz channel | **fixed 36, 40, 44 or 48** | channels 52–140 are `no IR, radar detection`; this fullmac driver can never transmit there. **Auto** can drift onto them. |

Verified working here: **channel 44, 80 MHz, fixed** → 240–400 Mbit/s at −31 dBm.

### Reinstalling from scratch on a fresh system

1. `sudo pacman -S --needed linux-firmware-broadcom iw` — the `brcmfmac` driver is in-tree,
   but the firmware blob lives in `linux-firmware-broadcom`, which is **not** pulled in by
   a minimal install.
2. Run `sudo ./wifi-5ghz-fix.sh`, which does all three parts.
3. Set the AP to **≤80 MHz** on a **fixed non-DFS channel** (36/40/44/48).

Steps 2 and 3 are both required. Step 2 alone gives you a 5 GHz band that never carries
traffic — which is exactly the trap this document exists to prevent. Do **not** install `broadcom-wl`/`bcmwl` — those are for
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
Band 1: + Band 2:              29 x 5 GHz channels
associated: 5220.0 MHz (ch44), -31 dBm
rx / tx  : 240.0 / 364.5 MBit/s     (peak observed 400 MBit/s)
VHT Capabilities (0x0c025820)  short GI (80 MHz), SU Beamformer/Beamformee
VHT RX/TX MCS: 3 streams, MCS 0-9
MAC unchanged: 00:90:4c:0d:f4:3e
2.4 GHz signal: -73 dBm -> -21/-51 dBm
```

Usable 5 GHz: **36, 40, 44, 48 only.** Channels 52-140 are `no IR, radar detection` (DFS)
and this fullmac driver can never transmit there. 144 and 149-165 are disabled outright.

## Diagnosing a regression

```bash
sudo ./wifi-5ghz-fix.sh --check
```

Reports the three parts separately so you can see which one broke. Useful raw checks:

```bash
iw reg get | sed -n 2p                                   # active domain
iw phy phy0 info | grep '5220.0 MHz'                     # (20.0 dBm) = good, (disabled) = bad
iw dev wlan0 link                                        # expect freq: 5xxx
journalctl -u iwd -b | grep CMD_TRIGGER_SCAN             # EINVAL = 5 GHz disabled
sudo iw dev wlan0 scan | grep -B2 -A1 'freq: 5'          # is the AP even on 5 GHz?
```

⚠️ **Do not diagnose by disconnecting first.** Disconnecting drops the AP's country IE, the
domain reverts, and 5 GHz goes `(disabled)` — so the act of testing destroys what you are
testing. Several hours were lost to exactly this. Keep the link up, or pin the domain first.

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

- ⚠️ **`swctrlmap_2g` / `swctrlmap_5g` / `boardflags3` FEM values.** Eleven NVRAM variants
  were tested here against 5 GHz association. **None of them mattered.** The published
  advice to tune these (kernel bug 193121, 2020-2026) addresses a different symptom on
  different boards. If 5 GHz will not associate on this board, look at the regulatory
  domain and the AP's channel width first — not the FEM maps.
- **"Band 2 appeared, therefore 5 GHz works."** It does not follow. The band existed for
  hours on this machine while never carrying a single frame.
- ⚠️ **`(disabled)` in `iw phy info` — and its inverse.** This card reports **every** 5 GHz
  channel as `(disabled)` while *actively associated on one at 400 Mbit/s*:

  ```
  $ iw phy phy0 info | grep 5200
          * 5200.0 MHz [40] (disabled)      <-- the channel currently carrying the link
  $ iw dev wlan0 link
          freq: 5200.0
          rx bitrate: 400.0 MBit/s
  ```

  The reason is that `iw reg get` returns **two** domains — a global one and a per-`phy#`
  one — and the per-channel flags printed by `iw phy info` do not reflect the phy's own
  domain. `status.sh` used to read those flags and reported a confident **FAIL on a fully
  working system**. It now asks what the radio is *doing* (`iw dev … link`) and only falls
  back to the regulatory domains. Same lesson as the band-2 trap, arriving from the opposite
  direction.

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

## Lessons

**1. Ask the hardware, don't infer from the layer above it.** The BANDLIST ioctl settled in
minutes what days of reasoning about regulatory domains and the `clm_blob` warning could not.

**2. Band presence is not association.** This document claimed success for hours on the
strength of `Band 2:` appearing. Exercise the thing: associate, and check `rx bitrate`.

**3. Verify that your test harness can actually observe what it claims to measure.**
Four successive harnesses here produced confident FAIL verdicts while measuring nothing:
one never left 2.4 GHz because `BandModifier=0.0` is ignored on this driver; one aborted on
a guard that was itself wrong; one called `iw scan` twice and got `-EBUSY`; one stopped iwd,
which *disabled the band it was testing*. A harness that cannot fail loudly will fail
quietly, and quiet failure reads exactly like a real negative result.

Same lesson as `../01-sound/`, `../02-touchbar/` and `../03-bluetooth/`: verify by
exercising the thing itself.
