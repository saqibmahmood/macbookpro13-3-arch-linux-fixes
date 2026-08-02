# 08 — Kernel updates fail: `Hook 'btrfs-overlayfs' cannot be found`

**Status: RESOLVED.** Verified by running `sudo mkinitcpio -P` to completion for both
`linux` and `linux-lts`, with both unified kernel images regenerated.

| | |
|---|---|
| Symptom | `==> ERROR: Hook 'btrfs-overlayfs' cannot be found`, initramfs/UKI build aborts |
| Affects | Omarchy on a **non-btrfs root** (ext4, xfs, …) |
| Root cause | The installer writes `btrfs-overlayfs` into `HOOKS`, but the hook only ships with `limine-mkinitcpio-hook`, which a non-btrfs install never pulls in |
| Fix | Make `HOOKS` match reality — **which direction depends on your filesystem** |
| Reboot | Not required (but the rebuilt image is what your *next* boot uses) |
| Risk | Low, backed up and reversible — but this is boot-path config, so read the validation section |

> **This is latent, not immediate.** Nothing breaks until the next initramfs rebuild. The
> images already on your ESP keep booting fine. You find out at the worst possible moment:
> during a kernel update, which installs a new kernel and then fails to build an image for
> it — leaving a stale initramfs against a kernel that no longer matches.

---

## Quick version

```bash
./mkinitcpio-hooks-fix.sh --check       # read-only: filesystem, hook audit, image freshness
sudo ./mkinitcpio-hooks-fix.sh          # fix, in whichever direction your filesystem needs
sudo mkinitcpio -P                      # REQUIRED - the rebuild is the proof
sudo ./mkinitcpio-hooks-fix.sh --revert
```

---

## The problem

Omarchy's installer drops this into `/etc/mkinitcpio.conf.d/omarchy_hooks.conf`:

```
HOOKS=(base udev plymouth keyboard autodetect microcode modconf kms keymap consolefont block encrypt filesystems fsck btrfs-overlayfs)
FILES+=(/etc/vconsole.conf)
```

Two things about that line matter:

1. It is a **drop-in**, and a bare `HOOKS=` in a drop-in *replaces* the list in
   `mkinitcpio.conf` rather than adding to it. Reading `/etc/mkinitcpio.conf` alone tells you
   nothing — the effective list is assembled from `mkinitcpio.conf` plus every
   `conf.d/*.conf` in sorted order, where `HOOKS=` replaces and `HOOKS+=` appends.
2. It names **`btrfs-overlayfs`**, which is what boots a btrfs snapshot from the Limine menu.

That hook ships in `limine-mkinitcpio-hook`. On a btrfs install Omarchy pulls that package in.
On any other filesystem it does not — so `HOOKS` names a hook with no install script, and
mkinitcpio refuses to build:

```
==> ERROR: Hook 'btrfs-overlayfs' cannot be found
```

---

## The fix depends on your filesystem — check, don't assume

This is the whole point of the script. Stripping the hook is **wrong** on btrfs; installing
the package is **pointless** on ext4.

| Root filesystem | What `btrfs-overlayfs` is | Correct action |
|---|---|---|
| **btrfs** | genuinely needed — it's how snapshot boot works | **Install** `limine-mkinitcpio-hook`. Never strip it. |
| ext4 / xfs / anything else | meaningless — there are no snapshots to boot | **Strip** it from the drop-in. |

`mkinitcpio-hooks-fix.sh` reads `findmnt -no FSTYPE /` and picks the branch. On a btrfs root it
changes nothing, prints the package to install, and exits non-zero — it will not quietly
remove a hook that your boot depends on.

The general rule underneath both branches, which is what the script actually enforces:

> **`HOOKS` must never name a hook that has no install script.**

So it audits *every* listed hook, not just this one. Anything else missing is reported and
left alone — silently deleting an unrecognised hook could break boot, and guessing is worse
than stopping.

---

## Do NOT fix this by editing Omarchy's source tree

The tempting shortcut is to neuter the installer script that writes this config:

```bash
# what NOT to do
echo 'exit 0' > ~/.local/share/omarchy/install/login/limine-snapper.sh
```

That is the wrong layer, for two reasons:

- `~/.local/share/omarchy` is a **live git checkout** that `omarchy update` pulls into. A
  modified tracked file there makes the next update fail with a merge conflict.
- It does not undo anything. By the time you stub it out, the script has already written
  `/etc/mkinitcpio.conf.d/omarchy_hooks.conf` — the damage is in `/etc`, and that is where it
  has to be repaired.

Machine-specific decisions belong in `/etc`. Upstream's tree stays pristine so that btrfs
users keep working code.

---

## Validation

```bash
sudo mkinitcpio -P
```

Nothing else counts. Expect, for **every** installed kernel:

```
==> Initcpio image generation successful
```

and, if you boot unified kernel images, also:

```
==> Unified kernel image generation successful
```

`./mkinitcpio-hooks-fix.sh --check` run as root also compares image timestamps against kernel
timestamps — **an image older than its kernel means a build failed at some point** and you are
booting a stale initramfs. That is the condition worth checking after any interrupted update.

These two warnings appear on this machine even when everything is correct, and are **not**
related:

```
==> WARNING: Possibly missing firmware for module: 'xhci_pci_renesas'
==> WARNING: Possibly missing firmware for module: 'qat_6xxx'
```

Both are for controllers this Mac does not have.

---

## Red herrings — do NOT chase

- **`/etc/mkinitcpio.conf`'s `HOOKS=` line.** It is *not* the effective list — a drop-in
  replaces it wholesale. Always compute the effective list, or run `--check`.
- **A missing `/boot/initramfs-*.img`.** If Omarchy set you up with unified kernel images
  there are no separate initramfs files at all; the images are `/boot/EFI/Linux/*.efi`. Their
  absence is not a fault.
- **An empty `ls /boot`.** The ESP is mounted `dmask=0077`, so a non-root `ls` returns
  *Permission denied*, which looks identical to an unmounted `/boot` if errors are hidden.
  Check `/proc/mounts`, not the listing.
- **`limine.conf` not being at any documented path.** With UKIs, there may be no
  `limine.conf` in the usual places. This does not mean the bootloader is misconfigured.
- **The `resume` hook** added by `omarchy_resume.conf`. On a zram-only swap setup it is inert
  — it is not what breaks the build, and removing it fixes nothing.

---

## Machine facts

- Root **ext4** on LUKS (`/dev/mapper/root`), ESP `/dev/nvme0n1p1` (300 MB, vfat) at `/boot`
- Boots **unified kernel images**: `/boot/EFI/Linux/arch-linux.efi` and `…-lts.efi`
- Bootloader `limine` 12.5.1-1; `limine-mkinitcpio-hook` **not** installed, correctly so
- `snapper` not installed; there is no btrfs on this machine at all
- Drop-ins in play: `macbook_spi_modules.conf` (`MODULES=(applespi …)`),
  `omarchy_hooks.conf`, `omarchy_resume.conf`, `thunderbolt_module.conf`
- Effective HOOKS after the fix:
  `base udev plymouth keyboard autodetect microcode modconf kms keymap consolefont block encrypt filesystems fsck resume`
- `limine-mkinitcpio-hook` lives in the **`omarchy`** pacman repo, if you are on btrfs and
  need it
