# 06 — Trackpad palm rejection (Apple SPI touchpad)

**Status: RESOLVED.** Verified by typing on the machine with palms resting where they
normally rest — the cursor no longer jumps or steals focus mid-sentence. `libinput
list-devices` reports `Disable-w-typing: enabled` once the quirk is in place **and the
session has been restarted**; the re-login is not optional.

| | |
|---|---|
| Symptom | Cursor jumps, focus changes and stray clicks while typing. No palm rejection. |
| Hardware | **Apple SPI Touchpad** (`applespi`), bus `spi` (`0x1c`), vendor `0x06CB` |
| Root cause | The keyboard reports vendor `0x0000`, so libinput's internal-keyboard quirk — which matches on `0x05AC` — never applies to it |
| Fix | One libinput quirk override matching the keyboard **by name** instead |
| Reboot | Not required — log out and back in |
| Risk | Very low; one file, nothing owned by a package is touched |

---

## Prerequisites

```bash
sudo pacman -S --needed libinput-tools    # for validation only
```

Note the split: the `libinput` **library** package does not ship the `libinput` CLI on Arch.
`libinput list-devices` and `libinput quirks list` live in **`libinput-tools`**. Confirmed:

```bash
$ pacman -Ql libinput | grep usr/bin      # (no output)
$ pacman -Ss '^libinput'
extra/libinput       1.31.3-1 [installed]  Input device management and event handling library
extra/libinput-tools 1.31.3-1              ... (debug utilities)
```

---

## Quick version

```bash
sudo ./palm-rejection-fix.sh
./palm-rejection-fix.sh --check       # read-only, no root
sudo ./palm-rejection-fix.sh --revert
```

Manual equivalent — create `/etc/libinput/local-overrides.quirks`:

```
[Apple SPI Keyboard Module]
MatchName=Apple SPI Keyboard
MatchUdevType=keyboard
AttrKeyboardIntegration=internal
```

Then **log out and back in.** libinput reads quirks when it initialises a device; an
already-running compositor keeps the old verdict. `hyprctl reload` does **not** re-evaluate
this — the decision is made below Hyprland, inside libinput.

---

## The problem

Typing is unusable: the palm resting near the trackpad moves the cursor and changes window
focus mid-sentence. macOS on the same hardware has no such issue, so the sensor is clearly
capable of reporting what is needed.

The obvious knob looks correct and does nothing. Hyprland's `disable_while_typing` defaults
to **`true`**, and `~/.config/hypr/input.conf` leaves it at the default:

```
# Enable the touchpad while typing
# disable_while_typing = false
```

So DWT is nominally on, and yet nothing is disabled while typing. Turning it explicitly on
changes nothing either — which is the tell that the setting is not the thing that is broken.

---

## Root cause

libinput enables disable-while-typing only when it can pair the touchpad with an **internal**
keyboard. An external keyboard is deliberately never paired — you do not want a USB keyboard
suppressing a touchpad. So everything depends on how the built-in keyboard is classified.

Here is what the Apple SPI keyboard actually reports:

```
$ grep -A3 'Name="Apple SPI Keyboard"' /proc/bus/input/devices
N: Name="Apple SPI Keyboard"
P: Phys=applespi/input0
S: Sysfs=/devices/.../spi-APP000D:00/input/input4
H: Handlers=sysrq kbd leds event4 tbkbd

I: Bus=001c Vendor=0000 Product=0000 Version=0000
             ^^^^^^^^^^^^^^^^^^^^^^
```

**Vendor `0x0000`, product `0x0000`.** The `applespi` driver does not populate an Apple
vendor ID on the keyboard input node. Now compare libinput 1.31.3's shipped quirk,
`/usr/share/libinput/50-system-apple.quirks`:

```
[Apple Internal Keyboard (SPI)]
MatchUdevType=keyboard
MatchBus=spi
MatchVendor=0x05AC              <-- never matches 0x0000
AttrKeyboardIntegration=internal
```

The match fails, `AttrKeyboardIntegration=internal` is never applied, libinput classifies the
built-in keyboard as **external**, refuses to pair it with the touchpad, and
disable-while-typing silently never engages. No warning is logged. The compositor setting is
honoured faithfully — it is just asking for a pairing that libinput has already ruled out.

### What is *not* broken

The touchpad half is fine, and this matters — it means the missing piece is only the typing
interlock, not palm detection as a whole. The touchpad quirk keys off a **different** vendor
ID, which the touchpad *does* report:

```
$ grep -A3 'Name="Apple SPI Touchpad"' /proc/bus/input/devices
I: Bus=001c Vendor=06cb Product=06d7
```

```
# The Linux applespi driver currently uses the Synaptics vendor for some reason
[Apple Laptop Touchpad (SPI) applespi driver]
MatchUdevType=touchpad
MatchBus=spi
MatchVendor=0x06CB              <-- matches
ModelAppleTouchpad=1
AttrSizeHint=104x75
AttrTouchSizeRange=150:130
AttrPalmSizeThreshold=1600
```

So `AttrTouchSizeRange` and `AttrPalmSizeThreshold` are already in force, and the hardware
supplies the data they need. The touchpad's ABS capability bitmask is
`ABS=27f800000000003`, which decodes to:

| Bit | Code | Meaning |
|---|---|---|
| 0, 1 | `ABS_X`, `ABS_Y` | single-touch position |
| 47 | `ABS_MT_SLOT` | multitouch slots |
| **48** | **`ABS_MT_TOUCH_MAJOR`** | **contact size — what touch-size palm rejection reads** |
| 49–51 | `ABS_MT_TOUCH_MINOR`, `ABS_MT_WIDTH_MAJOR/MINOR` | contact shape |
| 52–54 | `ABS_MT_ORIENTATION`, `ABS_MT_POSITION_X/Y` | orientation, per-slot position |
| 57 | `ABS_MT_TRACKING_ID` | slot tracking |

`ABS_MT_TOUCH_MAJOR` is present, so touch-size palm rejection has real input to work with.
Note that `ABS_MT_PRESSURE` (bit 58) is **absent** — this touchpad reports contact *size*,
never pressure, so any advice involving pressure thresholds does not apply here.

---

## Validation

```bash
libinput quirks list /dev/input/event4        # keyboard node - see below for finding it
```

Should now print `AttrKeyboardIntegration=internal`. Before the fix it prints nothing.

```bash
sudo libinput list-devices | grep -A14 'Apple SPI Touchpad'
```

Look for:

```
Disable-w-typing:     enabled
```

Find the right event nodes rather than assuming `event4`/`event5` — they move:

```bash
grep -E 'Name=|Handlers=' /proc/bus/input/devices | grep -A1 'Apple SPI'
```

**Then actually type.** Per this repo's recurring lesson, `Disable-w-typing: enabled` is
state, not proof. Write a paragraph with your palms resting where they normally rest. That
is the test.

If contact *while resting still* (not typing) is the remaining problem, the tunable is
`AttrPalmSizeThreshold` — add a touchpad override and lower it from `1600`. That is a
separate knob from DWT and worth changing only after DWT is confirmed working, so you are
not moving two variables at once.

---

## Red herrings — do NOT chase

- **`disable_while_typing` in the compositor.** It is already `true` by default and setting
  it explicitly changes nothing. The pairing is refused a layer below, in libinput.
- **`hyprctl reload`.** Reloads compositor config; does not make libinput re-classify an
  already-initialised device. Log out and back in.
- **Palm-detection docs about pressure thresholds.** This touchpad exposes no
  `ABS_MT_PRESSURE` at all (see the bitmask above). Only touch *size* applies.
- **The missing `libinput` command.** It is not a broken install — the CLI is in
  `libinput-tools`, a separate package from `libinput`.
- **Editing `/usr/share/libinput/50-system-apple.quirks` directly.** Pacman owns it and an
  update will overwrite you. `/etc/libinput/local-overrides.quirks` is the supported
  override path and is what this fix uses.

---

## Upstream

The real fix belongs in libinput or in `applespi`: either the driver should report the Apple
vendor ID on the keyboard node, or the shipped quirk should match by name/bus rather than by
a vendor ID the driver never sets. Until one of those lands, every `applespi` machine needs
this local override — this is not specific to `MacBookPro13,3`, and the same quirk has been
reported working on other Apple SPI machines under GNOME/Wayland
([Arch BBS 300477](https://bbs.archlinux.org/viewtopic.php?id=300477),
[gist by peterychuang](https://gist.github.com/peterychuang/5cf9bf527bc26adef47d714c758a5509)).

---

## Machine facts

- Touchpad **`Apple SPI Touchpad`**, `applespi/input1`, bus `spi` (`0x1c`), vendor `0x06CB`,
  product `0x06D7` — the driver reports the *Synaptics* vendor ID, which is why libinput's
  touchpad quirk matches on `0x06CB` rather than on Apple's `0x05AC`
- Keyboard **`Apple SPI Keyboard`**, `applespi/input0`, bus `spi`, vendor/product **`0x0000`**
- Both hang off `spi-APP000D:00`; module `applespi`
- libinput **1.31.3-1**, compositor Hyprland on Wayland
- `AttrPalmSizeThreshold=1600`, `AttrTouchSizeRange=150:130` come from libinput's shipped
  quirk and are already active — they are not set by this fix
