# 07 — Session dies when locking the screen (amdgpu VM fault in hyprlock)

**Status: RESOLVED.** Verified by locking and unlocking with `blur_passes = 1` — no crash,
and both the hyprlock coredump counter and the amdgpu `GPU fault detected` counter held
steady across the test.

⚠️ **The original failure was intermittent** — two crashes across two days, not one per lock —
so a single clean lock is not proof on its own. If it recurs, the counters will say so:
`coredumpctl list | grep -c hyprlock`. The wallpaper is the next lever (see below).

| | |
|---|---|
| Symptom | Locking the screen kills the lock screen and takes the session with it |
| Hardware | AMD **Radeon Pro 450/455/460** (Polaris / Baffin, `1002:67ef`) — drives the internal panel |
| Root cause | hyprlock's multi-pass blur triggers an amdgpu **VM fault** → gfx ring timeout → Mesa **aborts the process by design** |
| Fix | Reduce `blur_passes` in `hyprlock.conf`; optionally pre-downscale the wallpaper |
| Reboot | Not required — hyprlock reads its config at launch |
| Risk | Very low, config-only, fully reversible |

Occurred twice on this machine, same signature both times: **2026-08-01 17:16:34** and
**2026-08-02 18:07:16**.

---

## Quick version

```bash
./hyprlock-blur-fix.sh --check        # read-only: config, wallpaper size, crash history
./hyprlock-blur-fix.sh                # lower blur_passes to 1 (backs up first)
./hyprlock-blur-fix.sh --revert
```

Manual equivalent — in `~/.config/hypr/hyprlock.conf`:

```diff
 background {
     monitor =
     color = $color
     path = ~/.config/omarchy/current/background
-    blur_passes = 3
+    blur_passes = 1
 }
```

No restart needed. hyprlock reads its config when it launches, so the next lock uses it.

---

## The failure chain

Three separate things happen, and only the first is a bug in the usual sense.

### 1. hyprlock makes an illegal GPU access

```
Aug 02 18:07:16 kernel: amdgpu 0000:01:00.0: GPU fault detected: 147 0x00024402
Aug 02 18:07:16 kernel: amdgpu 0000:01:00.0:  Process hyprlock pid 10811 thread hyprlock:cs0 pid 10814
Aug 02 18:07:16 kernel: amdgpu 0000:01:00.0:   VM_CONTEXT1_PROTECTION_FAULT_ADDR   0x00000800
Aug 02 18:07:16 kernel: amdgpu 0000:01:00.0:   VM_CONTEXT1_PROTECTION_FAULT_STATUS 0x09044002
Aug 02 18:07:16 kernel: amdgpu 0000:01:00.0: VM fault (0x02, vmid 4, pasid 60) at page 2048, write from 'TC1'
```

`hyprlock:cs0` is Mesa's command-submission thread. The GPU was told to write somewhere it
had no mapping for.

### 2. The kernel resets the ring and revokes the context

```
Aug 02 18:07:18 kernel: amdgpu 0000:01:00.0: Dumping IP State
Aug 02 18:07:18 kernel: amdgpu 0000:01:00.0: [drm] AMDGPU device coredump file has been created
Aug 02 18:07:18 kernel: amdgpu 0000:01:00.0: ring gfx timeout, but soft recovered
```

"Soft recovered" means the *GPU* survived — the machine does not hang. But hyprlock's GL
context is now lost.

### 3. Mesa deliberately kills the process

```
Aug 02 18:07:18 systemd-coredump: Process 10811 (hyprlock) of user 1000 terminated abnormally with signal 6/ABRT
```

This is the part worth understanding, because it looks like a hyprlock bug and is not.
`abort()` is called straight out of Mesa's **amdgpu winsys**:

```
Stack trace of thread 10814 (hyprlock:cs0):
#0  abort (libc.so.6 + 0x256e2)
#1  libgallium-26.1.5-arch1.1.so + 0xbf9c23
#2  libgallium-26.1.5-arch1.1.so + 0xbfeea5
```

Those offsets sit above `amdgpu_winsys_create` (`+0xbf31e0`), i.e. inside
`src/gallium/winsys/amdgpu/`, and the corresponding message is present in the shipped binary:

```bash
$ strings -a /usr/lib/libgallium-26.1.5-arch1.1.so | grep 'has been rejected'
amdgpu: The CS has been rejected, see dmesg for more information (%i).
```

When a command submission is rejected because the context was lost, Mesa terminates any
process that did **not** ask for a robust GL context (`EGL_EXT_create_context_robustness`).
The reasoning upstream is that silently skipping submissions would look like a freeze. So:
**fix the VM fault and the abort disappears on its own.** There is nothing to fix in hyprlock's
error handling.

> Symbol caveat: Arch's debuginfod carries no Mesa debug symbols (it resolved krb5 and PAM
> but skipped libgallium), and freedesktop's GitLab is behind an anti-bot wall, so the frames
> above are attributed by symbol-offset bounds plus the string match rather than by a fully
> symbolized backtrace. The winsys attribution is solid; an exact source line is not claimed.

---

## Why blur is the suspect

Blur is the only meaningful GPU work hyprlock does. Two things make it heavier here than it
looks:

```
blur_passes = 3
```

and the wallpaper is far larger than the panel:

| | Pixels |
|---|---|
| Wallpaper `1-in-the-groove.jpg` | 5184 × 3456 = **17.9 MP** |
| Panel `eDP-1` | 2880 × 1800 = **5.2 MP** |

That is **3.5× more pixels than the display can show**, and blur cost scales directly with
pixel count. Three passes over 17.9 MP on a 2016-era Polaris part is a lot of work for a lock
screen.

Hence two independent levers, in order of preference:

1. **`blur_passes = 1`** — what the script does. Roughly a third of the blur work.
2. **Pre-downscale the wallpaper to 2880×1800** — another ~3.5×, and visually identical once
   blurred. Do this only if lever 1 proves insufficient, so you are not moving two variables
   at once.

Setting `blur_passes = 0` removes the effect entirely and is the definitive test if you want
certainty over aesthetics.

---

## You cannot dodge this by moving to the Intel GPU

The usual dual-GPU advice — force the compositor onto the iGPU with `AQ_DRM_DEVICES` — does
not apply, because on this machine the internal panel is wired to the **AMD** GPU:

```bash
$ for c in /sys/class/drm/card*-*/status; do echo "$c: $(cat $c)"; done
/sys/class/drm/card0-DP-5/status: disconnected        # card0 = i915
/sys/class/drm/card0-DP-6/status: disconnected
/sys/class/drm/card0-HDMI-A-1/status: disconnected
/sys/class/drm/card0-HDMI-A-2/status: disconnected
/sys/class/drm/card1-eDP-1/status: connected          # card1 = amdgpu  <-- the laptop screen
```

`card0` (i915) exposes **no eDP connector at all**. Anything drawing to the built-in display
goes through amdgpu. Note also that `renderD128` is the *AMD* node and `renderD129` is Intel —
the opposite of what people usually assume, so EGL device-selection advice copied from other
laptops will pick the wrong one here.

---

## Validation

Capture a baseline, then exercise it:

```bash
coredumpctl list --no-pager | grep -c hyprlock        # baseline count
journalctl --no-pager | grep -c "GPU fault detected"  # baseline count

# lock and unlock at least 5 times, leaving one lock sitting ~30s -
# both crashes happened within seconds of the lock screen appearing
omarchy system lock

coredumpctl list --no-pager | grep -c hyprlock        # want: unchanged
journalctl --no-pager | grep -c "GPU fault detected"  # want: unchanged
```

⚠️ **Touch ID does not work on this machine** (see [05-touchid](../05-touchid/)) and
`hyprlock.conf` sets `fingerprint:enabled = false`, so a password is the only way back in.
Know it before you start, and keep a TTY (`Ctrl+Alt+F2`) logged in as an escape hatch.

From the outside the failure looks like: the lock screen appears and then vanishes with no
password entered, or the session drops to a TTY.

---

## Red herrings — do NOT chase

- **"hyprlock has a crash bug."** It has an *unhandled GPU reset*, which Mesa turns into a
  deliberate `abort()`. The bug is the VM fault, one layer down.
- **The `SIGABRT` / `abort()` in the backtrace.** Not an assertion failure and not memory
  corruption. It is Mesa's designed response to a lost context, reached only after the kernel
  has already logged the VM fault. Read the kernel log first, always.
- **`ring gfx timeout, but soft recovered`.** "Soft recovered" refers to the *GPU*, not your
  session. The GPU is fine; the process is already dead.
- **`AQ_DRM_DEVICES` / forcing the Intel GPU.** The panel is on amdgpu — see above.
- **`amdgpu.dpm=0`, `amdgpu.aspm=0` and similar boot flags.** Widely suggested for unrelated
  amdgpu hangs. Nothing here points at power management: the fault is a bad address from a
  specific process at a specific moment, not an idle-state hang.
- **`hyprctl reload`.** Reloads Hyprland's config. `hyprlock.conf` is read by hyprlock at
  launch and is not part of that.

---

## Machine facts

- GPU **AMD Radeon Pro 450/455/460**, Polaris/Baffin, `1002:67ef` rev c7, at `0000:01:00.0`
- `card1` / `renderD128` = amdgpu (**drives `eDP-1`**); `card0` / `renderD129` = Intel HD 530
- Panel `eDP-1` at **2880×1800 @ 60 Hz**
- `hyprlock` 0.9.6-1, `hyprgraphics` 0.5.1-4, `mesa` 1:26.1.5-1, kernel `7.1.4-arch1-1`
- Crash thread is always `hyprlock:cs0` — Mesa's command-submission thread
- Kernel writes a GPU coredump at `/sys/class/drm/card1/device/devcoredump/data` when this
  fires; it is cleared on read and disappears on reboot, so capture it while it is fresh
