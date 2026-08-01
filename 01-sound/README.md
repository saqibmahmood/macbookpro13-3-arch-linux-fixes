# 01 — Internal speaker audio (Cirrus CS8409)

**Status: RESOLVED.** Working on both `7.1.4-arch1-1` and `6.18.39-1-lts`.

| | |
|---|---|
| Symptom | No sound from internal speakers. Headphones dead too. |
| Hardware | Cirrus Logic **CS8409** HDA bridge, subsystem `0x106b3900` |
| Root cause | Mainline driver only supports T2 Macs; T1 analog stages never initialised |
| Fix | AUR `snd-hda-macbookpro-dkms-git` + a `dkms.conf` path correction |
| Reboot | **Required** |
| Risk | Low — sound module only, cannot affect boot |

---

## Prerequisites

None of these ship with Arch's `base` meta — install them first:

```bash
sudo pacman -S --needed base-devel git dkms alsa-utils
# plus headers for each kernel you run, e.g. linux-headers and/or linux-lts-headers
```

- `dkms` + `base-devel` + `git` — building the AUR package
- Kernel headers — **one package per installed kernel** (`linux-headers`,
  `linux-lts-headers`, `linux-zen-headers`, …). Without them DKMS cannot build at all. The
  script treats missing headers as a hard error rather than silently skipping the kernel,
  and it builds for *every* kernel it finds — one or several, it does not assume a pair.
- `alsa-utils` — `amixer`, `aplay` for inspection
- A sound server (`pipewire pipewire-pulse pipewire-alsa wireplumber`) to actually route
  audio. Without it the amps come up but nothing plays.
- An AUR helper (`yay`/`paru`) is **optional** — the script falls back to `makepkg`.

Or just run `../install-prereqs.sh`.

---

## Quick version

```bash
./sound-fix.sh          # install + patch + build for all kernels
sudo reboot
# then PLAY AUDIO to verify
```

```bash
./sound-fix.sh --check    # read-only status, changes nothing
./sound-fix.sh --revert   # remove the package (sound breaks again)
```

⚠️ **Lower your volume before rebooting.** The amps come up loud and the hardware devices
have no volume control of their own.

⚠️ **Do not run this script as root.** `makepkg` refuses to run as root; the script sudos
only where it needs to.

---

## Step by step (what the script automates)

### 1. Confirm it is actually this problem

The giveaway is that *everything in software is already fine*:

```bash
systemctl --user status pipewire wireplumber      # active
pactl list sinks short                            # sink RUNNING, not muted
cat /proc/asound/card*/pcm0p/sub0/status          # hw_ptr ADVANCING while playing
```

If `hw_ptr` advances, the DAC is genuinely consuming samples — the audio is reaching the
codec and dying *after* it. No mixer or PipeWire change can fix that. Supporting signs:

```bash
amixer scontents | grep -iE 'master|speaker|headphone'   # nothing - only PCM + mic
ls /sys/bus/i2c/devices/*-00*                            # EMPTY - no amp driver bound
dmesg | grep -i 'autoconfig for CS8409'
#   line_outs=2 (0x24/0x25) type:speaker, speaker_outs=0, hp_outs=1 (0x2c)
#   ^ that is the GENERIC HDA parser, i.e. the fallback path
```

### 2. Install the driver

```bash
yay -S snd-hda-macbookpro-dkms-git
```

No AUR helper? `git clone https://aur.archlinux.org/snd-hda-macbookpro-dkms-git.git`
then `makepkg -si` inside it.

DKMS is chosen deliberately over the project's own install script, so the driver rebuilds
itself across kernel updates. That matters here because **two kernels are installed**.

### 3. Fix `dkms.conf` — this recurs on every package update

```bash
sudo sed -i 's|BUILT_MODULE_LOCATION\[0\]="build/hda"|BUILT_MODULE_LOCATION[0]="build/hda/codecs/cirrus"|' \
  /usr/src/snd-hda-macbookpro-0.1/dkms.conf
```

Kernel 6.17+ moved HDA codecs into a `codecs/cirrus/` subdirectory. Without this you get:

```
Error! Build of build/hda/snd-hda-codec-cs8409.ko failed ... exited 7
```

**That is not a compile failure.** The module compiles fine and exits 0 — DKMS simply looks
in the wrong directory afterwards. Read the error carefully or you will waste an hour
chasing a build problem that does not exist.

### 4. Build for every installed kernel

```bash
for k in $(ls /lib/modules/); do
  sudo dkms install --force snd-hda-macbookpro/0.1 -k "$k"
done
```

Run it for every kernel you have — one is fine, the script loops over whatever exists.

`PRE_BUILD` re-downloads the kernel source each time, ~1 minute per kernel.

### 5. Reboot, then play audio

---

## Validation

```bash
pacman -Q snd-hda-macbookpro-dkms-git      # 0.1-3
dkms status snd-hda-macbookpro             # installed, for BOTH kernels
modinfo -n snd_hda_codec_cs8409            # MUST be .../updates/dkms/...
lsmod | grep cs8409                        # ~192512 bytes, NOT ~40960
```

Two independent signals the **patched** driver is live rather than the in-tree one:

- module size **~190 KB** vs **40960 bytes** in-tree
- `snd_hda_scodec_component` is loaded and in use by it

Known-good current state:

```
/lib/modules/7.1.4-arch1-1/updates/dkms/snd-hda-codec-cs8409.ko.zst
snd_hda_codec_cs8409   192512  1
snd_hda_scodec_component    20480  1 snd_hda_codec_cs8409
```

---

## Two traps

**1. The mixer is NOT a valid success check.** ⚠️

The obvious plan is to look for `Master` / `Speaker` / `Headphone` controls appearing.
**Sound works and those controls never appear.** The card still exposes only `PCM` + mic
controls, exactly as when it was broken — the patched driver brings the amplifiers up
without exposing extra ALSA controls. This was misread as failure once already.

**The only reliable test is playing actual audio.**

**2. Card numbering is not stable across kernels.**

CS8409 was card **1** under `6.18.39-1-lts` but card **0** (`PCH`) under `7.1.4-arch1-1`.
Always resolve through `/proc/asound/cards`; never hardcode `-c1`.

---

## Notes

- Subsystem `0x106b3900` is explicitly matched in `patch_cirrus_new84.h`,
  `patch_cirrus_real84.h` and `patch_cirrus_apple.h`, including amplifier bring-up. The
  driver's comments label that id as MacBookPro**14,3** while DMI here says **13,3** —
  dispatch is on codec id, and it drives 13,3 correctly.
- Secure Boot is **disabled (unsupported)** on this machine, so DKMS MOK signing is
  irrelevant. No key enrollment needed.
- Driver logs via `myprintk`: `dmesg | grep cs_8409` shows where init stopped.
- Bypasses if it ever regresses: HDMI/DP audio, a USB DAC, or Bluetooth.
