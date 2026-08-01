# Third-party components and provenance

This repository bundles work by other people. Everything below is credited here so the
origin of each piece is unambiguous.

---

## `02-touchbar/src/`

**Licence:** GPL-2.0 (`SPDX-License-Identifier: GPL-2.0` in every `.c`; full text in
`02-touchbar/src/LICENSE`)

| | |
|---|---|
| Original | [roadrunner2/macbook12-spi-driver](https://github.com/roadrunner2/macbook12-spi-driver) — effectively unmaintained |
| Fork used | [F13-Kr1pt0n/macbook-pro-touchbar-driver](https://github.com/F13-Kr1pt0n/macbook-pro-touchbar-driver) — last commit 2025-09-02 |
| Modified here | yes — four local fixes, see below |

The fork does not compile or run correctly as shipped. The changes made here are recorded
in **`02-touchbar/touchbar-fixes.patch`** and explained in `02-touchbar/README.md`:

1. move `struct tb_touch` above `struct appletb_device` (fork cannot compile on any
   kernel ≥ 6.15 without this)
2. `usb_set_configuration()` → `usb_driver_set_configuration()` (fixes an unkillable
   probe-context deadlock)
3. `tb_mode_param` newline handling (documented workaround, not a code change)
4. restore upstream's abort-and-reprobe sequencing in `appleib_hid_probe()` (this is what
   makes the Touch Bar *display* work)

Per GPL-2.0, the complete corresponding source is included and the modifications are
marked. Compiled `.ko` files are **not** committed — they are built on demand.

---

## `04-wifi-5ghz/brcmfmac43602-pcie.txt`

**Licence: unclear — see below.**

NVRAM configuration data for the Broadcom BCM43602. Origin chain:

1. Broadcom BCM43602 board configuration, as shipped inside vendor Windows drivers
2. Posted to [kernel bugzilla 193121](https://bugzilla.kernel.org/show_bug.cgi?id=193121)
   as **attachment 290569** by Andy Holst, 2020-07-26, derived from a VFIO trace of the
   Windows driver
3. One line changed here — `swctrlmap_2g` — per Vincent Tremblay's analysis posted to the
   same bug on 2026-07-18

This file is **not** covered by the repository licence. It is hardware configuration data
originating with Broadcom, redistributed for years within the Linux community through that
public bug report, but never released under a clear licence.

If that ambiguity matters to you, delete the file and have the script fetch it instead:

```bash
curl -A 'curl/8.5.0' -o brcmfmac43602-pcie.txt \
     'https://bugzilla.kernel.org/attachment.cgi?id=290569'
sed -i 's|^swctrlmap_2g=.*|swctrlmap_2g=0x02020202,0x01010101,0x02020202,0x00000000,0x000000ff|' \
     brcmfmac43602-pcie.txt
```

That reproduces the bundled file exactly (md5 `98a55f7e12e9e48b2abce2e2bde5cbd3`).

**No firmware binary is redistributed here.** The `brcmfmac43602-pcie.bin` blob comes from
your distribution's `linux-firmware-broadcom` package; this file only configures it.

---

## `01-sound/`

No third-party code is bundled. `sound-fix.sh` installs the AUR package
`snd-hda-macbookpro-dkms-git`, which packages
[davidjo/snd_hda_macbookpro](https://github.com/davidjo/snd_hda_macbookpro) (GPL-2.0).

---

## `03-bluetooth/`

No third-party code. The fix removes a file; the driver is in-tree.

---

## Everything else

Scripts, documentation and the diagnostic method in this repository are original work,
licensed under GPL-2.0 (see `LICENSE`) to stay compatible with the bundled driver source.
