#!/bin/bash
#
# Read-only health check for every MacBookPro13,3 fix in this repo.
# CHANGES NOTHING. Safe to run any time, as a normal user.
#
# Usage: ./status.sh

set -u

ok()   { printf '  \033[32m OK \033[0m %s\n' "$*"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; FAILED=1; }
skip() { printf '  \033[33mSKIP\033[0m %s\n' "$*"; SKIPPED=1; }
note() { printf '       %s\n' "$*"; }
hdr()  { printf '\n\033[1m%s\033[0m\n' "$*"; }

FAILED=0
SKIPPED=0

# A missing tool means "cannot tell", NOT "broken". Reporting a false failure here
# would be worse than reporting nothing.
have() {
	command -v "$1" >/dev/null 2>&1 && return 0
	skip "$2 (needs '$1' - sudo pacman -S --needed $3)"
	return 1
}

printf '\033[1mMacBookPro13,3 hardware fix status\033[0m\n'
printf 'kernel: %s   model: %s\n' "$(uname -r)" "$(cat /sys/class/dmi/id/product_name 2>/dev/null)"

# ------------------------------------------------------------------ 01 sound
hdr "01  Sound (CS8409)"
if pacman -Q snd-hda-macbookpro-dkms-git >/dev/null 2>&1; then
	ok "package $(pacman -Q snd-hda-macbookpro-dkms-git | awk '{print $2}')"
else
	bad "snd-hda-macbookpro-dkms-git not installed"
fi
MOD=$(modinfo -n snd_hda_codec_cs8409 2>/dev/null)
case "$MOD" in
	*/updates/dkms/*) ok "patched DKMS module in use" ;;
	"")               bad "snd_hda_codec_cs8409 not found" ;;
	*)                bad "in-tree module in use: $MOD" ;;
esac
SZ=$(lsmod | awk '$1=="snd_hda_codec_cs8409"{print $2}')
if [ -n "${SZ:-}" ] && [ "$SZ" -gt 100000 ]; then
	ok "loaded, size $SZ (patched)"
else
	bad "loaded size ${SZ:-none} - expected ~192512, in-tree is ~40960"
fi
if have dkms "per-kernel build status" dkms; then
	for k in $(ls /lib/modules/); do
		if dkms status snd-hda-macbookpro 2>/dev/null | grep -q "$k.*installed"; then
			ok "built for $k"
		else
			bad "NOT built for $k"
		fi
	done
fi
note "mixer controls are NOT a success check here - play actual audio"

# ------------------------------------------------------------------ 02 touchbar
hdr "02  Touch Bar (T1 iBridge)"
if [ "$(systemctl is-enabled apple-touchbar.service 2>/dev/null)" = enabled ]; then
	ok "apple-touchbar.service enabled"
else
	bad "apple-touchbar.service not enabled"
fi
[ "$(systemctl is-active apple-touchbar.service 2>/dev/null)" = active ] \
	&& ok "service active" || bad "service not active"
lsmod | grep -q '^apple_ibridge' && ok "apple_ibridge loaded" || bad "apple_ibridge not loaded"
lsmod | grep -q '^apple_ib_tb'   && ok "apple_ib_tb loaded"   || bad "apple_ib_tb not loaded"
N=0; GOOD=0
for d in /sys/bus/hid/devices/*8600*; do
	[ -e "$d" ] || continue
	N=$((N+1))
	[ "$(basename "$(readlink -f "$d/driver" 2>/dev/null)")" = apple-ibridge-hid ] && GOOD=$((GOOD+1))
done
[ "$N" -gt 0 ] && [ "$GOOD" = "$N" ] && ok "$GOOD/$N HID interfaces on apple-ibridge-hid" \
	|| bad "$GOOD/$N HID interfaces on apple-ibridge-hid (want 2/2)"
compgen -G "/sys/bus/hid/devices/0003:05AC:8600.*/fnmode" >/dev/null \
	&& ok "appletb_probe completed (fnmode present)" || bad "appletb_probe did not complete"
if journalctl -k -b --no-pager 2>/dev/null | grep -q 'switching Touch Bar to cfg=2'; then
	bad "'switching Touch Bar to cfg=2' present - fix 4 not in effect"
else
	ok "no cfg=2 switch (fix 4 in effect)"
fi
if dkms status 2>/dev/null | grep -q '^macbook12-spi-driver.*: installed'; then
	bad "macbook12-spi-driver is DKMS-INSTALLED - this can deadlock boot, remove it"
fi
note "look at the Touch Bar - sysfs state is not proof"

# ------------------------------------------------------------------ 03 bluetooth
hdr "03  Bluetooth (BCM20703A2)"
if [ -e /lib/firmware/brcm/BCM.hcd ]; then
	bad "/lib/firmware/brcm/BCM.hcd EXISTS - this breaks Bluetooth"
else
	ok "no stray BCM.hcd"
fi
[ "$(systemctl is-active bluetooth 2>/dev/null)" = active ] \
	&& ok "bluetooth.service active" || bad "bluetooth.service not active"
if have bluetoothctl "controller presence" bluez-utils; then
	if bluetoothctl list 2>/dev/null | grep -q '^Controller'; then
		ok "$(bluetoothctl list 2>/dev/null | head -1)"
	else
		bad "no controller available"
	fi
fi
note "confirm with: bluetoothctl --timeout 15 scan on"

# ------------------------------------------------------------------ 04 wifi
hdr "04  WiFi 5 GHz (BCM43602)"
if [ -f /lib/firmware/brcm/brcmfmac43602-pcie.txt ]; then
	ok "1/3 NVRAM override present"
else
	bad "1/3 NVRAM override missing - no 5 GHz band at all"
fi
# 2/3 regulatory. NOTE: do NOT read the '(disabled)' flags from `iw phy info`.
# brcmfmac carries its own per-phy regulatory domain (`iw reg get` prints a
# phy#N block separate from the global one), and the per-channel flags do not
# reflect it - this card reports EVERY 5 GHz channel as '(disabled)' while
# actively associated on one at 400 Mbit/s. Reading those flags produced a
# confident FAIL on a working system. Ask what the radio is DOING instead.
WLDEV=$(ls /sys/class/net/ 2>/dev/null | grep -E '^wl' | head -1)
LINKFREQ=$(iw dev "${WLDEV:-wlan0}" link 2>/dev/null | awk '/freq:/{print int($2); exit}')
PHY5=$(iw reg get 2>/dev/null | awk '/^phy#/{p=1} p&&/\(5[0-9][0-9][0-9]/{c++} END{print c+0}')
GLOB5=$(iw reg get 2>/dev/null | awk '/^global/{g=1} /^phy#/{g=0} g&&/\(5[0-9][0-9][0-9]/{c++} END{print c+0}')
REGC=$(iw reg get 2>/dev/null | awk '/^country/{gsub(/:/,"",$2); print $2; exit}')
if [ -n "${LINKFREQ:-}" ] && [ "$LINKFREQ" -ge 5000 ] 2>/dev/null; then
	ok "2/3 associated on 5 GHz right now (${LINKFREQ} MHz) - definitive"
elif [ "${PHY5:-0}" -gt 0 ]; then
	ok "2/3 the phy's own regdomain permits 5 GHz ($PHY5 range(s))"
elif [ "${GLOB5:-0}" -gt 0 ]; then
	note "2/3 global regdomain ${REGC:-?} permits 5 GHz, but the phy advertises none"
else
	bad "2/3 no 5 GHz in either the phy or global (${REGC:-?}) regulatory domain"
fi
# 3/3 iwd must be told to prefer 5 GHz; it defaults to 2.4
if grep -qs 'BandModifier5GHz' /etc/iwd/main.conf; then
	ok "3/3 iwd [Rank] prefers 5 GHz"
else
	bad "3/3 iwd [Rank] not set - will stay on 2.4 GHz"
fi
PHY=$(ls /sys/class/ieee80211/ 2>/dev/null | head -1)
if ! command -v iw >/dev/null 2>&1; then
	skip "band/VHT checks (needs 'iw' - sudo pacman -S --needed iw)"
elif [ -n "$PHY" ]; then
	BANDS=$(iw phy "$PHY" info 2>/dev/null | grep -cE '^[[:space:]]+Band [0-9]')
	CH5=$(iw phy "$PHY" info 2>/dev/null | grep -cE '^[[:space:]]+\* 5[0-9]{3}\.[0-9] MHz')
	VHT=$(iw phy "$PHY" info 2>/dev/null | grep -c 'VHT Capabilities')
	[ "$BANDS" -ge 2 ] && ok "$BANDS bands on $PHY" || bad "$BANDS band(s) on $PHY - want 2"
	[ "$CH5" -gt 0 ]   && ok "$CH5 x 5 GHz channels" || bad "no 5 GHz channels"
	[ "$VHT" -gt 0 ]   && ok "VHT (802.11ac) advertised" || bad "no VHT"
	FREQ=$(iw dev wlan0 link 2>/dev/null | awk '/freq:/{print $2}')
	SIG=$(iw dev wlan0 link 2>/dev/null | awk '/signal:/{print $2, $3}')
	if [ -n "${FREQ:-}" ]; then
		case "$FREQ" in
			5*) ok "associated on 5 GHz ($FREQ MHz, $SIG)" ;;
			*)  note "associated on $FREQ MHz ($SIG) - 5 GHz available but not in use"
			    note "  iwctl station wlan0 disconnect && iwctl station wlan0 connect <SSID>" ;;
		esac
	else
		note "not associated"
	fi
else
	bad "no wireless phy found"
fi

# ------------------------------------------------------------------ 06 trackpad
hdr "06  Trackpad palm rejection (Apple SPI)"
KBD_VENDOR=$(grep -B2 'Name="Apple SPI Keyboard"' /proc/bus/input/devices 2>/dev/null \
             | grep -o 'Vendor=[0-9a-f]\+' | head -1 | cut -d= -f2)
KBD_EVENT=$(grep -A4 'Name="Apple SPI Keyboard"' /proc/bus/input/devices 2>/dev/null \
            | grep -o 'event[0-9]\+' | head -1)
if [ -z "$KBD_EVENT" ]; then
	bad "no Apple SPI Keyboard - is applespi loaded?"
else
	ok "keyboard at /dev/input/$KBD_EVENT (vendor 0x${KBD_VENDOR:-????})"
fi
# The quirk may have been added by hand, so match on content, not on our markers.
QF=/etc/libinput/local-overrides.quirks
if [ -f "$QF" ] \
   && grep -qE '^[[:space:]]*MatchName[[:space:]]*=[[:space:]]*Apple SPI Keyboard[[:space:]]*$' "$QF" \
   && grep -qE '^[[:space:]]*AttrKeyboardIntegration[[:space:]]*=[[:space:]]*internal[[:space:]]*$' "$QF"; then
	ok "keyboard-internal quirk present in $QF"
else
	bad "no Apple SPI Keyboard quirk in $QF - disable-while-typing cannot engage"
fi
if have libinput "libinput's own verdict" libinput-tools; then
	if [ -n "$KBD_EVENT" ] \
	   && libinput quirks list "/dev/input/$KBD_EVENT" 2>/dev/null | grep -q 'AttrKeyboardIntegration=internal'; then
		ok "libinput applies AttrKeyboardIntegration=internal"
	else
		bad "libinput does NOT apply AttrKeyboardIntegration to the keyboard"
	fi
	if [ "$(id -u)" -eq 0 ]; then
		DWT=$(libinput list-devices 2>/dev/null | awk '/Apple SPI Touchpad/,/^$/' \
		      | awk -F: '/Disable-w-typing/{gsub(/^[[:space:]]+/,"",$2); print $2}')
		case "${DWT:-}" in
			enabled)  ok "Disable-w-typing: enabled" ;;
			disabled) bad "Disable-w-typing: disabled - quirk present but not taking effect; re-login?" ;;
			*)        note "could not read Disable-w-typing" ;;
		esac
	else
		note "run as root to also read 'Disable-w-typing'"
	fi
fi
note "a re-login is required after adding the quirk - libinput classifies at device init"
note "state is not proof - type a paragraph with your palms resting normally"

# ------------------------------------------------------------------ 07 hyprlock
hdr "07  Lock screen / amdgpu VM fault"
HL=$HOME/.config/hypr/hyprlock.conf
if [ -f "$HL" ]; then
	BP=$(grep -E '^[[:space:]]*blur_passes[[:space:]]*=' "$HL" | head -1 \
	     | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
	if [ -z "$BP" ]; then
		note "no blur_passes set in hyprlock.conf (hyprlock default is 2)"
	elif [ "$BP" -le 1 ] 2>/dev/null; then
		ok "blur_passes = $BP (reduced)"
	else
		bad "blur_passes = $BP - this is what faulted the GPU; see 07-hyprlock-gpu-crash/"
	fi
else
	skip "hyprlock.conf not found at $HL"
fi
PANEL=""
for m in /sys/class/drm/card*-eDP-*/modes; do
	[ -e "$m" ] && PANEL=$(head -1 "$m" 2>/dev/null) && break
done
BGP=$(grep -E '^[[:space:]]*path[[:space:]]*=' "$HL" 2>/dev/null | head -1 | sed 's/.*=[[:space:]]*//')
BGP=${BGP/#\~/$HOME}
if [ -n "$BGP" ] && [ -e "$BGP" ] && command -v identify >/dev/null 2>&1; then
	BGD=$(identify -format '%wx%h' "$BGP" 2>/dev/null)
	BGW=${BGD%x*}; PW=${PANEL%x*}
	if [ -n "${BGW:-}" ] && [ -n "${PW:-}" ] && [ "$BGW" -gt "$PW" ] 2>/dev/null; then
		note "wallpaper $BGD vs panel $PANEL - oversized, blur does wasted work"
	else
		ok "wallpaper $BGD vs panel $PANEL"
	fi
fi
NCORE=$(coredumpctl list --no-pager 2>/dev/null | grep -c hyprlock)
NFAULT=$(journalctl --no-pager 2>/dev/null | grep -c "GPU fault detected")
note "hyprlock coredumps so far: ${NCORE:-0}   amdgpu GPU faults: ${NFAULT:-0}"
note "these are counters, not pass/fail - record them, lock 5+ times, re-run"
note "state is not proof - actually lock the screen"

# ------------------------------------------------------------------ 08 mkinitcpio
hdr "08  Kernel updates (mkinitcpio hooks)"
ROOTFS=$(findmnt -no FSTYPE / 2>/dev/null)
ok "root filesystem is ${ROOTFS:-unknown}"
# Effective HOOKS: mkinitcpio.conf, then conf.d in sorted order. '=' replaces, '+=' appends.
EH=$(grep -hE '^[[:space:]]*HOOKS=' /etc/mkinitcpio.conf 2>/dev/null | tail -1 \
     | sed 's/^[[:space:]]*HOOKS=(//; s/)[[:space:]]*$//')
for f in $(ls /etc/mkinitcpio.conf.d/*.conf 2>/dev/null | sort); do
	while IFS= read -r l; do
		case "$l" in
			*HOOKS+=\(*) EH="$EH $(printf '%s' "$l" | sed 's/.*HOOKS+=(//; s/)[[:space:]]*$//')" ;;
			*HOOKS=\(*)  EH=$(printf '%s' "$l" | sed 's/.*HOOKS=(//; s/)[[:space:]]*$//') ;;
		esac
	done < <(grep -E '^[[:space:]]*HOOKS\+?=' "$f" 2>/dev/null)
done
MISS=""
for h in $EH; do
	[ -e "/usr/lib/initcpio/install/$h" ] || [ -e "/etc/initcpio/install/$h" ] || MISS="$MISS $h"
done
if [ -z "$MISS" ]; then
	ok "all listed hooks have install scripts - mkinitcpio can build"
else
	bad "HOOKS names hooks with no install script:$MISS"
	case "$ROOTFS" in
		btrfs) note "root IS btrfs - install it, do NOT strip: pacman -S limine-mkinitcpio-hook" ;;
		*)     note "root is $ROOTFS - see 08-mkinitcpio-hooks/ to strip btrfs-overlayfs" ;;
	esac
fi
# A stale image is the symptom users actually notice; /boot is often root-only.
if [ -r /boot ]; then
	NEWEST_K=0; OLDEST_IMG=""
	for k in /boot/vmlinuz-*; do
		[ -e "$k" ] || continue
		t=$(stat -c %Y "$k" 2>/dev/null); [ "${t:-0}" -gt "$NEWEST_K" ] && NEWEST_K=$t
	done
	for img in /boot/EFI/Linux/*.efi /boot/initramfs-*.img; do
		[ -e "$img" ] || continue
		t=$(stat -c %Y "$img" 2>/dev/null)
		[ "${t:-0}" -lt "$NEWEST_K" ] && OLDEST_IMG="$OLDEST_IMG $(basename "$img")"
	done
	if [ -n "$OLDEST_IMG" ]; then
		bad "image(s) older than the newest kernel:$OLDEST_IMG - rerun: sudo mkinitcpio -P"
	else
		ok "boot images are newer than the kernels"
	fi
else
	skip "image freshness (/boot is root-only here - re-run with sudo)"
fi
note "a clean 'sudo mkinitcpio -P' is the only real proof"

# ------------------------------------------------------------------ summary
hdr "Summary"
if [ "$FAILED" = 0 ] && [ "$SKIPPED" = 0 ]; then
	printf '  \033[32mAll checks passed.\033[0m\n\n'
	exit 0
fi
if [ "$FAILED" = 0 ]; then
	printf '  \033[32mAll runnable checks passed\033[0m, but some were skipped for missing tools.\n'
	printf '  Install everything with: ./install-prereqs.sh\n\n'
	exit 0
fi
printf '  \033[31mSome checks failed - see above.\033[0m\n'
printf '  Each fix folder has its own README.md and script.\n\n'
exit 1
