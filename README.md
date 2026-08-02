# Hardware Fixes: MacBookPro13,3 on Arch Linux

**Sound · Touch Bar · Bluetooth · WiFi 5 GHz · Trackpad · Lock screen · Kernel updates**

Everything needed to bring a **15" MacBook Pro 2016 (T1, A1707 / `MacBookPro13,3`)** to
fully working hardware on Arch. Each fix is self-contained: its own folder, its own
step-by-step guide, its own script. Nothing here is monolithic — apply only what you need.

All seven fixes are **applied and verified working** — each one exercised on the hardware, not
merely reported as healthy by sysfs — and they survive a reboot.

Most of this applies to the whole T1 generation — the WiFi and sound fixes are known to
work on `MacBookPro13,1`/`13,2`/`13,3` and `14,1`/`14,2`/`14,3`; the Touch Bar fix targets
the T1 iBridge (`05AC:8600`) found in the Touch Bar models of both generations. It will
**not** help T2 machines (2018+), which mainline already supports.

Two of them have different reach. The **trackpad** fix ([06](06-trackpad/)) is not
Mac-model-specific at all — it applies to *any* machine using the `applespi` driver,
including the 12" MacBook and T2 models, because the cause is a vendor ID the driver never
sets. The **lock screen** fix ([07](07-hyprlock-gpu-crash/)) only concerns the 15" models
that have the discrete AMD GPU (`13,3`/`14,3`); the 13" models have no `amdgpu` to fault.
The **kernel update** fix ([08](08-mkinitcpio-hooks/)) is not Mac-specific either — it hits
any Omarchy install on a non-btrfs root, on any hardware, and its script branches on your
actual filesystem rather than assuming ext4.

| # | Fix | Status | Script | Reboot | Risk |
|---|---|---|---|---|---|
| [01](01-sound/) | **Sound** — internal speakers (CS8409) | ✅ working | `sound-fix.sh` | yes | low |
| [02](02-touchbar/) | **Touch Bar** — T1 iBridge, keys + display | ✅ working | `touchbar-fix.sh` | no | ⚠️ medium |
| [03](03-bluetooth/) | **Bluetooth** — BCM20703A2 | ✅ working | `bluetooth-fix.sh` | no | low |
| [04](04-wifi-5ghz/) | **WiFi 5 GHz** — BCM43602 | ✅ working | `wifi-5ghz-fix.sh` | no | ⚠️ medium |
| [05](05-touchid/) | **Touch ID** — T1 Secure Enclave | ⛔ impossible | *(none — read why)* | — | — |
| [06](06-trackpad/) | **Trackpad palm rejection** — Apple SPI touchpad | ✅ working | `palm-rejection-fix.sh` | no | low |
| [07](07-hyprlock-gpu-crash/) | **Lock screen crash** — amdgpu VM fault in hyprlock | ✅ working | `hyprlock-blur-fix.sh` | no | low |
| [08](08-mkinitcpio-hooks/) | **Kernel updates fail** — stray `btrfs-overlayfs` hook | ✅ working | `mkinitcpio-hooks-fix.sh` | no | low |

✅ exercised on real hardware · ⛔ not possible

```bash
./install-prereqs.sh --dry-run   # show what's needed, install nothing
./install-prereqs.sh             # install it
./status.sh                      # read-only: check every fix, changes nothing
```

---

## Prerequisites — assume nothing is installed

Arch's `base` meta ships only:

> bash · coreutils · file · findutils · gawk · grep · gzip · iproute2 · iputils · pacman ·
> **pciutils** · procps-ng · psmisc · sed · shadow · systemd · tar · util-linux · xz

Everything below is therefore genuinely **absent on a fresh install**, including `sudo`.
Run `./install-prereqs.sh`, or install by hand:

```bash
sudo pacman -S --needed sudo kmod git base-devel dkms make \
                        bluez bluez-utils iw usbutils \
                        linux-firmware-broadcom alsa-utils

# plus headers for EACH kernel you have installed - only the ones you actually use:
sudo pacman -S --needed linux-headers          # if you run `linux`
sudo pacman -S --needed linux-lts-headers      # if you run `linux-lts`
```

`./install-prereqs.sh` works this out for you: it reads `/lib/modules/` and requests the
matching `-headers` package for every kernel present (`linux`, `-lts`, `-zen`, `-hardened`,
`-rt`). **You do not need both `linux` and `linux-lts`** — one kernel is fine, and every
script here loops over whatever is installed rather than assuming a pair.

| Package | Needed by | Why |
|---|---|---|
| `dkms`, `base-devel`, `git` | 01 | build the AUR sound driver |
| **`linux-headers`** (or `-lts`/`-zen`/…) | 01, 02 | **one per installed kernel** — nothing can build without them |
| `alsa-utils` | 01 | `amixer` / `aplay` for inspection |
| `kmod` | all | `insmod`, `modprobe`, `lsmod` |
| `usbutils`, `make` | 02 | `lsusb`; `make` only to rebuild after a kernel update |
| `bluez`, `bluez-utils` | 03 | the daemon and `bluetoothctl` |
| **`iw`** | 04 | **required** — every WiFi validation reads `iw phy` |
| `linux-firmware-broadcom` | 03, 04 | the `brcmfmac43602-pcie.bin` blob the NVRAM configures |

Deliberately **not** installed for you, because the choice is yours and the wrong one
breaks things:

- **Network client** — `iwd` (what this machine uses) or `networkmanager`
- **Sound server** — `pipewire pipewire-pulse pipewire-alsa wireplumber`. Without one the
  amplifiers come up but nothing routes to them.
- **AUR helper** — `yay`/`paru` optional; `sound-fix.sh` falls back to plain `makepkg`.

Every fix script now **refuses to run** and prints the exact `pacman` line if something it
needs is missing, so you cannot get a misleading half-result.

---

## Recommended order on a fresh install

1. **[03 Bluetooth](03-bluetooth/)** — instant, zero risk, removes one file.
2. **[04 WiFi 5 GHz](04-wifi-5ghz/)** — no reboot, and gets you a fast network for the rest.
3. **[01 Sound](01-sound/)** — needs a reboot, so batch it.
4. **[02 Touch Bar](02-touchbar/)** — last; read its ⛔ DKMS warning first.

Every script supports the same three modes:

```bash
./<fix>.sh              # apply
./<fix>.sh --check      # read-only status (some scripts; status.sh covers all)
sudo ./<fix>.sh --revert  # undo
```

---

## ⚠️ Read before applying anything

**Never `dkms install` the Touch Bar driver.** Its modalias is the ACPI device `APP7777`,
which exists on this machine, so udev would auto-load it at **boot** — and one of the bugs
it had deadlocks the boot itself, unrecoverably. Details in [02-touchbar](02-touchbar/).
`sudo sysctl -w kernel.sysrq=1` before any hand experimentation; the default mask here is
`16` (sync only), so REISUB cannot save you.

**Two fixes place unowned files under `/lib/firmware/`.** That is precisely what broke
Bluetooth on this machine in the first place, so both are deliberate and tracked:

| File | Owner | Purpose |
|---|---|---|
| `/lib/firmware/brcm/BCM.hcd` | *none* — **must not exist** | breaks Bluetooth (fix 03 removes it) |
| `/lib/firmware/brcm/brcmfmac43602-pcie.txt` | *none* — deliberately added | enables WiFi 5 GHz (fix 04 adds it) |

If Bluetooth regresses after applying the WiFi fix, run `wifi-5ghz-fix.sh --revert` first —
that NVRAM sets BT-coexistence board flags.

---

## The one lesson this machine taught eight times

**Verify by exercising the hardware, not by reading state.**

Every single one of these fixes had a moment where sysfs, mixer contents, or a log line
suggested the wrong conclusion:

- **Sound** — `Master`/`Speaker` mixer controls *never appear*, even when sound works
  perfectly. The planned success check was wrong.
- **Touch Bar** — `hci0`-style presence in sysfs proved nothing; `appletb_probe()` returns
  **silently** when `hid-sensor-hub` steals an interface. No log, no error.
- **Bluetooth** — `hci0` was present in `rfkill` and sysfs the entire time it was broken.
- **WiFi** — twice. First, a `clm_blob` warning and regulatory theories sent the
  investigation the wrong way for days; one debug module reload settled it. Then `Band 2:`
  appearing in `iw phy` was reported as "5 GHz works" when the band never carried a frame —
  and four successive test harnesses returned confident FAILs while measuring nothing at
  all, one of them by disabling the very band it was testing. Then a **fifth** time, from the
  opposite direction: `status.sh` read the `(disabled)` flags out of `iw phy info` and failed
  a link that was carrying 400 Mbit/s at that exact moment.
- **Trackpad** — `disable_while_typing` was `true` the whole time it did nothing, and
  `Disable-w-typing: enabled` is still only state. The proof is typing with your palms down.
- **Lock screen** — the backtrace says `SIGABRT` in hyprlock, which reads as a hyprlock bug.
  It is Mesa deliberately killing the process, three layers after the actual fault. The
  kernel log had the real cause and was two lines away.
- **Kernel updates** — `/etc/mkinitcpio.conf` showed a perfectly valid `HOOKS=` line. The
  effective list came from a drop-in that replaced it, and named a hook that did not exist.
  Reading the obvious file gave the wrong answer.

Play the audio. Look at the Touch Bar. Scan for real devices. Associate to the AP **and
check the bitrate**. And before trusting a test harness, prove it can observe what it claims
to measure — a harness that cannot fail loudly will fail quietly.

---

## Machine facts

| | |
|---|---|
| Model | `MacBookPro13,3` (15" 2016, A1707, **T1** — not T2), board `Mac-A5C67F76ED83108C` |
| Kernels tested | `7.1.4-arch1-1` and `6.18.39-1-lts`; any single kernel works too |
| Desktop | Hyprland |
| Network stack | **iwd + systemd-networkd** — NetworkManager is inactive, `nmcli` is not installed |
| Secure Boot | disabled (unsupported) — DKMS MOK signing is irrelevant |
| `sudo` | requires a password |

Hardware touched by these fixes:

| Component | Chip | Driver |
|---|---|---|
| Audio | Cirrus **CS8409** (+ CS42L83 on I2C), subsystem `0x106b3900` | `snd-hda-codec-cs8409` (DKMS) |
| Touch Bar | Apple **T1 / iBridge**, USB `05AC:8600`, ACPI `APP7777` | `apple-ibridge` + `apple-ib-tb` (out-of-tree) |
| Bluetooth | Broadcom **BCM20703A2**, UART-attached | `hci_uart_bcm` (in-tree) |
| Touch ID | Apple **T1 Secure Enclave** via iBridge, cfg 2 iface 7 | *none — see [05](05-touchid/)* |
| WiFi | Broadcom **BCM43602** `[14e4:43ba]` / `[106b:015a]` | `brcmfmac` (in-tree) + NVRAM + regdomain |
| Trackpad | Apple **SPI touchpad**, bus `spi`, vendor `0x06CB` — keyboard reports `0x0000` | `applespi` (in-tree) + libinput quirk |
| GPU | Intel **HD 530** `[8086:191b]` + AMD **Radeon Pro 45x/460** `[1002:67ef]` | `i915` + `amdgpu` (both in-tree) |
| Boot | **ext4** root on LUKS, 300 MB vfat ESP, **unified kernel images** | `limine` + `mkinitcpio` |

Two things that look related and are not: the Bluetooth and WiFi chips are both Broadcom,
and WiFi logs a *missing* `brcmfmac43602-pcie.Apple Inc.-MacBookPro13,3.bin` (`-2` ENOENT)
that is entirely expected. Do not conflate them.

---

## Known-unfixable

- **Touch ID.** The sensor is wired to the T1's Secure Enclave, not to the CPU; fingerprint
  data never reaches the host. Unsupported on every Apple platform including t2linux and
  Asahi. [05-touchid](05-touchid/) records the exact vendor-specific USB interface and why
  decoding it still would not produce a login — read it before spending any time here.
- **Wi-Fi 7 / MLO networks.** The BCM43602 has no WPA3-SAE support in firmware and no SAE
  offload or external-auth path in the driver, so SAE-only SSIDs fail with `EPERM`. Use the
  legacy SSID. Documented in [04-wifi-5ghz](04-wifi-5ghz/) so it is not re-investigated.
- **Newer BCM43602 firmware.** `7.35.177.61` (Nov 2015) is the only build ever shipped.
  Broadcom stated on kernel bug 193121 that there will never be another.

---

## Licence and credits

Scripts and documentation here are **GPL-2.0** (see `LICENSE`), chosen for compatibility
with the bundled Touch Bar driver source.

This repository bundles third-party work — a GPL-2.0 kernel driver fork, and Broadcom NVRAM
data whose licensing is unclear. **See [THIRD-PARTY.md](THIRD-PARTY.md)** for the full
provenance of each component and how to avoid the ambiguous one.

Standing on the shoulders of: [roadrunner2](https://github.com/roadrunner2/macbook12-spi-driver)
and [F13-Kr1pt0n](https://github.com/F13-Kr1pt0n/macbook-pro-touchbar-driver) for the Touch
Bar driver, [davidjo](https://github.com/davidjo/snd_hda_macbookpro) for the audio driver,
and the many contributors to [kernel bug 193121](https://bugzilla.kernel.org/show_bug.cgi?id=193121)
— particularly Andy Holst and Vincent Tremblay — for the WiFi NVRAM work.

## Contributing

Different model, different kernel, or a value that needed changing? Open an issue with the
output of `./status.sh` plus `lspci -nn | grep -i net` and
`cat /sys/class/dmi/id/product_name`.
