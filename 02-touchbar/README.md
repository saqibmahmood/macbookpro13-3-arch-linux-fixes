# 02 — Touch Bar (T1 iBridge, USB 05AC:8600)

**Status: RESOLVED.** Keys **and** display working on `7.1.4-arch1-1`, `6.18.39-1-lts` and `7.3.6-11-omarchy`.

| | |
|---|---|
| Symptom | Touch Bar completely dead — no lights, no keys |
| Hardware | Apple **T1 / iBridge**, USB `05AC:8600`, ACPI device `APP7777` |
| Root cause | Required driver is out-of-tree; mainline only supports T2 |
| Fix | Pre-patched `apple-ibridge` + `apple-ib-tb` modules + a boot service |
| Reboot | Not required |
| Risk | Medium — see the DKMS warning below |

---

## Prerequisites

```bash
sudo pacman -S --needed kmod usbutils make
# plus headers for the kernel you are running, e.g. linux-headers or linux-lts-headers
```

- `kmod` — `insmod`/`lsmod` (present in practice as a systemd dependency)
- `usbutils` — `lsusb`, used to confirm the iBridge is present
- `make` + headers for the **running** kernel — **required.** The `.ko` files are *not*
  committed (they are kernel-version specific), so `touchbar-fix.sh` builds them from the
  bundled GPL-2.0 source on first run, into a temporary directory, and installs the result
  to `/usr/local/lib/macbook-touchbar/<kernel>/`. Only the kernel you are booted into
  matters; run the installer again after booting a different one.

Or just run `../install-prereqs.sh`.

---

## Quick version

```bash
sudo ./touchbar-fix.sh          # install service + load modules, takes effect now
```

```bash
./touchbar-fix.sh --check       # read-only status, changes nothing
sudo ./touchbar-fix.sh --revert # remove service and unload
```

Then **look at the Touch Bar.** State is not proof on this machine.

---

## ⛔ Read this before doing anything

**Never `dkms install` this driver.**

`apple-ibridge`'s modalias is the ACPI device `APP7777`, and
`/sys/bus/acpi/devices/APP7777:00` exists on this machine. A DKMS install makes udev
auto-load the module **during boot** — and before fix 2 below, that deadlocked the boot
itself, unrecoverably. The installer refuses to run if it detects a DKMS install and tells
you how to remove it:

```bash
sudo dkms remove macbook12-spi-driver/0+git.315 --all
```

That stale package is `AUTOINSTALL=yes` and will keep failing on every kernel update
regardless.

Also, before experimenting by hand: `sudo sysctl -w kernel.sysrq=1`. The default mask here
is `16` (sync only), so REISUB cannot reboot you out of a deadlock. Not persistent.

---

## The problem

Mainline kernel 7.1.4 ships Touch Bar drivers, but they only match **T2** hardware:

| Module | Matches PID |
|---|---|
| `hid-appletb-kbd` | `0x8302` |
| `hid-appletb-bl` | `0x8102` |

Neither matches `0x8600`, so they can never bind. `hid-generic` claims the device instead
and the Touch Bar does nothing. **Nothing is misconfigured — the required driver simply is
not built.**

The pre-existing `/usr/src/macbook12-spi-driver-0+git.315/` DKMS package never built: six
errors of pure kernel API drift (`asm/unaligned.h` moved to `linux/unaligned.h` in 6.12,
`acpi_driver.owner` removed, `hid_driver.report_fixup` return type now `const __u8 *`,
`platform_driver.remove` now returns `void`). It also builds a redundant `applespi` that
conflicts with the in-tree one. Abandoned.

---

## The solution

Base: **<https://github.com/F13-Kr1pt0n/macbook-pro-touchbar-driver>** — a fork of
`roadrunner2/macbook12-spi-driver`, last commit 2025-09-02. It drops `applespi`, fixes all
the API drift, and adds `tb_mode` / `prefer_apple_ib` parameters.

**The fork does not work as shipped.** Four fixes were required. All are captured in
`touchbar-fixes.patch`; the patched source is in **`src/`** — a single tree, because fix 4
removed the `LINUX_VERSION_CODE` gate and every kernel now compiles identical code.

Kernel 7.3 needs one more code change, fix 6 below. It is in `src/` and in the patch too.

### Fix 1 — `struct tb_touch` used before it is defined

```
apple-ib-tb.c:174: error: field 'touch' has incomplete type
```

`struct appletb_device` embeds `struct tb_touch` **by value** at line 174, but that struct
is not defined until line 206. Cannot compile on *any* kernel ≥6.15 — proof the fork was
never built against the versions it claims to support.

**Fix:** move the `struct tb_touch` definition above `struct appletb_device`. Pure code
motion.

### Fix 2 — `usb_set_configuration()` from probe context → unkillable deadlock

`insmod apple-ibridge.ko` hung forever in `D` state. Ctrl+C and SIGKILL do nothing; only a
reboot recovers. The kernel names it outright:

```
INFO: task insmod:62785 is blocked on a mutex likely owned by task insmod:62785.
```

`apple_ib_set_tb_mode()` called the **synchronous** `usb_set_configuration()` at
`apple-ibridge.c:242`. That tears down and rebinds every interface on the device, while
probe context already holds those interface locks → self-deadlock. Reproduced identically
on 7.1.4 and 6.18-lts, so it is not version-specific.

**Fix:** use the **async** `usb_driver_set_configuration()` — the API that exists precisely
for this, and what upstream already used elsewhere.

### Fix 3 — `tb_mode_param` silently ignored via sysfs

`appleib_parse_tb_mode_param()` uses bare `strcmp()` with no `strstrip`, and anything
unmatched falls through to `TB_MODE_AUTO` (which prefers display mode). So
`echo keyboard > ...` stores `"keyboard\n"`, never matches, and you silently get the wrong
mode.

**Workaround (no code change):** use `printf keyboard` with no trailing newline, or pass it
on the `insmod` line. Verify with:

```bash
od -c /sys/module/apple_ibridge/parameters/tb_mode_param
```

### Fix 4 — probe continued instead of aborting → **this is the display fix**

Symptom: function keys worked, display stayed completely black.

Diffing against a fresh upstream clone showed `appletb_set_tb_disp()` and
`appletb_send_hid_report()` are **byte-identical** between fork and upstream. The display
*code* was never broken. The difference is sequencing in `appleib_hid_probe()`:

| | when USB config != `APPLETB_BASIC_CONFIG` (=1) |
|---|---|
| upstream | `usb_driver_set_configuration()` then **`return rc ? rc : -ENODEV;`** — abort, let re-enumeration re-probe from a clean state |
| fork (≥6.15 branch) | calls `apple_ib_set_tb_mode()` and **continues into probe regardless** |

Probing a device mid-re-enumeration left it half-initialised: mode commands landed, display
commands did not.

**Fix:** delete the fork's `#if LINUX_VERSION_CODE >= KERNEL_VERSION(6,15,0)` branch so
upstream's abort-and-reprobe runs on all kernels. This also removes the version gate, so
lts and non-lts now take identical code paths.

### Fix 5 (runtime, not code) — `hid-sensor-hub` steals the second HID interface

USB config 1 exposes **two** HID interfaces (`1-3:1.2` and `1-3:1.3`). `appletb_probe()`
only initialises when it holds **both**:

```c
if (tb_dev->mode_info.hdev && tb_dev->disp_info.hdev)   /* apple-ib-tb.c:1076 */
```

`hid-sensor-hub` grabs `1-3:1.3`, so the condition never passes and probe returns
**silently** — no log, no sysfs, no lights. Genuinely hard to debug because nothing
complains.

**Fix:** unbind it and hand it to `apple-ibridge-hid`. `touchbar-enable.sh` does this
automatically, polling because the USB re-enumeration is asynchronous and the device names
are not stable immediately after load.

### Fix 6 — kernel 7.3 removed `struct acpi_driver`

```
apple-ibridge.c:1083:15: error: variable 'appleib_driver' has initializer but incomplete type
apple-ibridge.c:1084:10: error: 'struct acpi_driver' has no member named 'name'
```

`apple-ibridge` registered itself with `module_acpi_driver()`. Kernel 7.3 removed `struct acpi_driver`, so the module no longer compiles.

**Fix:** register it as a platform driver that matches `APP7777` through `acpi_match_table`. The ACPI core already creates the platform device `APP7777:00`, and the driver now binds to it. Probe and remove take the `platform_device`, the `SOCW` method is looked up through `ACPI_HANDLE(dev)`, and suspend/resume read the driver data with `dev_get_drvdata()`. The same source still compiles on 6.18-lts. The modalias stays `acpi*:APP7777:*`, so the DKMS warning above still applies.

---

## Step by step (what the script automates)

```bash
# 1. the runtime script
sudo install -m755 touchbar-enable.sh /usr/local/bin/

# 2. the boot service
sudo install -m644 apple-touchbar.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now apple-touchbar.service
```

The service is `Type=oneshot`, `RemainAfterExit=yes`, ordered `After=systemd-udev-settle`
so USB enumeration has settled, and carries `SuccessExitStatus=0 1` so a failure can never
block boot.

Manual equivalent, if you want to do it by hand once:

```bash
cd src
sudo insmod ./apple-ibridge.ko tb_mode_param=keyboard
sudo insmod ./apple-ib-tb.ko fnmode=1 idle_timeout=-1 dim_timeout=-1
printf 0003:05AC:8600.0010 | sudo tee /sys/bus/hid/drivers/hid-sensor-hub/unbind
printf 0003:05AC:8600.0010 | sudo tee /sys/bus/hid/drivers/apple-ibridge-hid/bind
```

**Deliberately not DKMS** — see the warning at the top. A script also makes the
interface-steal ordering explicit, which a DKMS install could not.

### Where things land

| Path | What |
|---|---|
| `/usr/local/lib/macbook-touchbar/<kernel>/` | built `.ko` for that kernel |
| `/usr/local/bin/touchbar-enable.sh` | runtime loader |
| `/etc/systemd/system/apple-touchbar.service` | boot unit |

Override the module directory by setting `MODDIR=` in `/etc/default/macbook-touchbar`.
`touchbar-enable.sh` also falls back to running straight out of a checkout, so you can test
without installing.

### After a kernel update

Modules are built per kernel version. Re-run the installer once on the new kernel:

```bash
sudo ./touchbar-fix.sh
```

It detects that no build exists for the running kernel and compiles one. To build by hand:

```bash
make -C /lib/modules/$(uname -r)/build M=$PWD/src modules
```

---

## Validation

```bash
./touchbar-fix.sh --check
```

or by hand:

```bash
systemctl status apple-touchbar.service
journalctl -k -b | grep -iE "apple-ibridge|MBP14|Touch Bar"
for d in /sys/bus/hid/devices/*8600*; do
  echo "$(basename $d) -> $(basename $(readlink -f $d/driver))"
done
```

Healthy output:

- service `active (exited)`, logs `touchbar: initialised (keys and display active)`
- **both** `8600.*` devices bound to `apple-ibridge-hid`
- `fnmode` present under `/sys/bus/hid/devices/0003:05AC:8600.*/` — this is the proof
  `appletb_probe()` completed
- **NO** `switching Touch Bar to cfg=2 (display)` line ← its *absence* proves fix 4 took
  effect

Known-good current state:

```
0003:05AC:8600.0001 -> apple-ibridge-hid
0003:05AC:8600.0002 -> apple-ibridge-hid
```

Reference values: `fnmode=1`, `idle_timeout=-1`, `dim_timeout=-1`.

**Then look at the Touch Bar.** Sysfs state has been misleading on this machine more than
once.

---

## Reference

USB configs (`lsusb -d 05ac:8600 -v`):

| Config | Interfaces | Notes |
|---|---|---|
| **1** | 4 (HID on 2, 3) | `APPLETB_BASIC_CONFIG` — **the one to use** |
| 2 | 8 (HID on 2, 6) | "display" mode; the fork's `auto` picks this — it does not work |
| 3 | 6 (HID on 2, 3) + CDC | unused |

`fnmode`: `0`=F-keys only · `1`=special keys, fn switches (default) · `2`=inverse ·
`3`=special only
`idle_timeout` / `dim_timeout`: `-1`=always on / never dim · `-2`=auto · `0`=off

---

## Wrong turns — do NOT revisit

Recorded only so they are not re-derived. All disproven:

- **"Nested `hid_register_driver()` causes the deadlock."** Wrong — it was
  `usb_set_configuration()` (fix 2). The kernel log named it; the guess preceded the log.
- **"Booting `linux-lts` avoids the deadlock."** Wrong — reproduced identically there.
- **"The black display is a dim/idle timeout."** Wrong. Forcing `idle_timeout=-1`,
  `dim_timeout=-1` and a full OFF→ON cycle produced no flicker at all.
- **"The black display is unfixable — the hardware ignores the command."** Wrong. Fix 4
  resolved it completely. The display path was never broken, only the sequencing into it.
- **"The fork is tuned for MBP14,3 so the display report format must differ."** Plausible,
  and wrong. The bytes are byte-identical to upstream.

The fork is one person's unmaintained work and shipped an uncompilable bug — treat as
experimental. If the Touch Bar misbehaves, `tb_mode_param=keyboard` is the safe mode.
