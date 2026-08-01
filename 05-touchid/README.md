# 05 — Touch ID fingerprint sensor

**Status: ⛔ NOT POSSIBLE. Do not attempt.** No fix, no script, no workaround.

This directory exists purely so nobody re-investigates. The blocker is architectural, not
a missing driver, and it has defeated far better-resourced projects than this one.

| | |
|---|---|
| Symptom | Touch ID does nothing under Linux; no biometric device appears at all |
| Hardware | Sensor wired to the **Apple T1 Secure Enclave**, exposed via the iBridge (`05AC:8600`) |
| Root cause | Fingerprint data never reaches the host — matching happens inside the SEP |
| Status upstream | Unsupported on **every** Apple platform, T1 and T2 alike |
| Workaround | External USB reader + `fprintd`, or a FIDO2 key — see below |

---

## What is actually on the bus

The iBridge exposes three USB configurations. Dumping all of them
(`lsusb -d 05ac:8600 -v`) accounts for every interface:

| Config | Interfaces | Purpose |
|---|---|---|
| **1** | 4 | `0,1` UVC camera · `2,3` HID — **this is what we run** (`APPLETB_BASIC_CONFIG`) |
| **2** | 8 | the macOS configuration — see below |
| 3 | 6 | UVC + HID + CDC, unused |

Config 2 in full: `0,1` Video (FaceTime camera), `2` HID, `3` Audio/Video,
`4` Communications, `5` CDC Data, `6` HID (ambient light sensor), and:

```
Configuration 2, Interface 7
  bInterfaceClass       255  Vendor Specific
  bInterfaceSubClass    249  [unknown]
  bInterfaceProtocol     17
  bNumEndpoints           2
    bEndpointAddress   0x05  EP 5 OUT   bulk, 512 bytes
    bEndpointAddress   0x88  EP 8 IN    bulk, 512 bytes
```

**That is the Touch ID channel.** It is the only vendor-specific interface on the device,
and it exists only in the macOS configuration. Ronald Tschalär — author of the
`apple-ibridge` driver this repo ships — wrote when submitting it upstream:

> *"No information is currently known on how to access the fingerprint sensor (other than
> it's apparently via one of the extra interfaces available in the OS X USB
> configuration)."*

Interface 7 is that interface. Recording the descriptor here because it does not appear to
be written down anywhere else.

### An irony worth knowing

`02-touchbar/` deliberately pins the device to **config 1**, because config 2 is what
triggered the unkillable probe-context deadlock (fix 2 in that directory). So on a working
system **the fingerprint interface is not even enumerated** — and the configuration that
exposes it is the configuration that used to hang the machine.

Verify with:

```bash
cat /sys/bus/usb/devices/1-3/bConfigurationValue    # -> 1
```

---

## Why decoding that protocol still would not give you a login

This is the part that makes it more than "nobody has written the driver yet."

The sensor is **not wired to your CPU.** It is wired to the T1's Secure Enclave Processor.
Per Apple's own security documentation, the raster scan is vectorised inside the SEP,
matched inside the SEP, and discarded. The fingerprint data *"can't be accessed by the OS
on your device or by any applications running on it."* The host receives only an encrypted
match assertion, over a session cryptographically paired with macOS.

So even with the USB framing on interface 7 fully reverse-engineered, Linux would still
have to establish a session the SEP trusts. **That pairing is the real wall**, and it is
not a protocol problem — it is a cryptographic one, by design.

Apple states directly that disabling Secure Boot — mandatory to boot Linux — breaks the
Touch ID trust chain for precisely this reason.

## Prior art — everyone has failed at this

| Project | Scope | Touch ID |
|---|---|---|
| [t2linux](https://wiki.t2linux.org/state/) | T2 Macs (2018–2020) — audio, WiFi, keyboard, trackpad, Touch Bar all working | ❌ unsupported |
| [Asahi Linux](https://asahilinux.org/docs/hw/soc/sep/) | Apple Silicon — has *documented* the SEP in detail | ❌ not implemented |
| [libfprint](https://fprint.freedesktop.org/supported-devices.html) | 100+ readers supported | ❌ no Apple driver |

t2linux is substantially better resourced than the T1 community and has landed nearly all
other hardware. Touch ID remains unsupported there. Nobody has cracked this on **any**
Apple platform.

Confirming locally that nothing biometric exists:

```bash
lsusb -v 2>/dev/null | grep -iE 'biometric|fingerprint'   # nothing
ls /sys/class/ | grep -iE 'fp|biometric'                  # nothing
```

No USB interface on this machine reports biometric class `0x0D`.

---

## What you can have instead

Omarchy ships the PAM integration already — it just needs a reader `libfprint` supports:

```bash
omarchy setup security fingerprint    # wires up sudo, polkit and the lock screen
omarchy remove security fingerprint   # undo
```

Any cheap external USB fingerprint reader from the
[libfprint supported list](https://fprint.freedesktop.org/supported-devices.html) gives you
the login experience Touch ID would have. Note `fprintd`/`libfprint` are **not installed by
default** — the Omarchy command handles that.

Other options:

- **FIDO2 / YubiKey** via `pam_u2f` — arguably better than a fingerprint for laptop login,
  and works with no reverse-engineering at all
- **Bluetooth proximity unlock** — your BCM20703A2 works fine (see `../03-bluetooth/`)
- ❌ **Howdy** face-unlock is out — it needs an **IR** camera, and the iBridge exposes a
  plain RGB UVC FaceTime camera

---

## If you insist on trying

For the record, the only viable route:

1. Install macOS alongside Linux
2. Capture interface 7 traffic — hardware USB analyser, or a VFIO passthrough MMIO trace
   (the same technique that produced the WiFi NVRAM in
   [kernel bug 193121](https://bugzilla.kernel.org/show_bug.cgi?id=193121))
3. Decode the protocol
4. Hit the SEP pairing wall

Months of work, near-zero probability of a working login. **Documented so you can decide
not to do it.**
