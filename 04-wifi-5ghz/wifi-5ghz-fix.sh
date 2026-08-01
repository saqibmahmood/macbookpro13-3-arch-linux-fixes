#!/bin/bash
#
# 5 GHz WiFi fix for MacBookPro13,3 (BCM43602) on Arch.
#
# Problem:  iw phy lists only "Band 1:" - no 5 GHz at all, no VHT, weak 2.4 GHz signal.
# Cause:    the chip's OTP/NVRAM is never read, so the firmware comes up believing the
#           board is 2.4 GHz-only. It answers BRCMF_C_GET_BANDLIST with "1 band, 2.4 GHz"
#           and reports 5 GHz bw_cap=0, so brcmfmac never even allocates a 5 GHz band.
#           NOT regulatory - proven, see WIFI-NOTES.md.
# Fix:      supply the missing NVRAM as /lib/firmware/brcm/brcmfmac43602-pcie.txt.
#
# One-shot fix - NOT a boot service. No package owns that filename, so it persists across
# updates. See WIFI-NOTES.md for the full analysis and provenance of the file.
#
# Usage: sudo ./wifi-5ghz-fix.sh [--revert]

set -u

SRC="$(dirname "$(readlink -f "$0")")/brcmfmac43602-pcie.txt"
DEST=/lib/firmware/brcm/brcmfmac43602-pcie.txt
STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo backup)

die()  { echo "wifi-5ghz-fix: $*" >&2; exit 1; }
info() { echo "wifi-5ghz-fix: $*"; }

[ "$(id -u)" -eq 0 ] || die "must be run as root (sudo $0)"

# ---------------------------------------------------------------- prerequisites
# `iw` is NOT part of Arch's base meta. Without it every validation below reports
# zero bands and the script would wrongly claim the fix failed.
missing=""
command -v iw       >/dev/null 2>&1 || missing="$missing iw"
command -v modprobe >/dev/null 2>&1 || missing="$missing kmod"
# The NVRAM only configures the firmware; the firmware blob itself must be present.
[ -e /lib/firmware/brcm/brcmfmac43602-pcie.bin ] || \
[ -e /lib/firmware/brcm/brcmfmac43602-pcie.bin.zst ] || \
	missing="$missing linux-firmware-broadcom"
if [ -n "$missing" ]; then
	echo "wifi-5ghz-fix: missing prerequisites:$missing" >&2
	echo "  sudo pacman -S --needed$missing" >&2
	echo "  (a WiFi client is also needed to connect: iwd, or networkmanager)" >&2
	exit 1
fi

phy_name() { ls /sys/class/ieee80211/ 2>/dev/null | head -1; }

reload() {
	info "reloading brcmfmac (WiFi drops for ~20s) ..."
	modprobe -r brcmfmac_wcc 2>/dev/null
	modprobe -r brcmfmac 2>/dev/null
	sleep 2
	modprobe brcmfmac || die "modprobe brcmfmac failed"
	for _ in $(seq 1 30); do
		[ -n "$(phy_name)" ] && break
		sleep 1
	done
	sleep 3
}

# ---------------------------------------------------------------- revert mode
if [ "${1:-}" = "--revert" ]; then
	[ -e "$DEST" ] || die "nothing to revert - $DEST does not exist"
	if owner=$(pacman -Qo "$DEST" 2>/dev/null); then
		die "REFUSING to remove $DEST - it is owned by: $owner"
	fi
	mv -v "$DEST" "$DEST.disabled.$STAMP" || die "could not move $DEST"
	reload
	info "reverted. 5 GHz will be gone again - that is the point of --revert."
	info "bands now: $(iw phy "$(phy_name)" info 2>/dev/null | grep -cE '^[[:space:]]+Band [0-9]')"
	exit 0
fi

# ---------------------------------------------------------------- sanity checks
if ! grep -qi "MacBookPro13,3" /sys/class/dmi/id/product_name 2>/dev/null; then
	info "WARNING: this is not a MacBookPro13,3."
	info "         This NVRAM is board-specific (boardtype=0x61b, boardrev=0x1421)."
	info "         On other boards it can make WiFi worse, not better."
	read -r -p "Continue anyway? [y/N] " reply
	[ "$reply" = "y" ] || [ "$reply" = "Y" ] || exit 1
fi

lspci -nn 2>/dev/null | grep -q "14e4:43ba" || \
	info "WARNING: BCM43602 [14e4:43ba] not found on PCI - continuing anyway"

[ -f "$SRC" ] || die "missing payload: $SRC"
grep -q '^aa5g=7'                   "$SRC" || die "$SRC has no aa5g=7 - wrong file"
grep -q '^boardtype=0x61b'          "$SRC" || die "$SRC is not the 0x61b board config"
grep -q '^swctrlmap_2g=0x02020202'  "$SRC" || die "$SRC missing the 2.4 GHz swctrlmap fix"

# Never clobber a file a package legitimately owns.
if [ -e "$DEST" ] && owner=$(pacman -Qo "$DEST" 2>/dev/null); then
	die "REFUSING to overwrite $DEST - it is owned by: $owner
    linux-firmware has started shipping this file. Compare before replacing it."
fi

# ---------------------------------------------------------------- apply
if [ -e "$DEST" ]; then
	if cmp -s "$SRC" "$DEST"; then
		info "$DEST already matches the payload - reloading anyway."
	else
		info "backing up differing existing file"
		cp -a "$DEST" "$DEST.disabled.$STAMP" || die "backup failed"
	fi
fi

info "installing NVRAM override -> $DEST"
info "  md5 $(md5sum "$SRC" | cut -d' ' -f1), $(stat -c%s "$SRC") bytes"
install -m 0644 -o root -g root "$SRC" "$DEST" || die "install failed"

# ---------------------------------------------------------------- reload
reload

PHY=$(phy_name)
if [ -z "$PHY" ]; then
	info "NO wireless phy came back - auto-reverting so you are not left without WiFi"
	rm -f "$DEST"
	reload
	die "reverted. Investigate with: journalctl -k -b | grep brcmfmac"
fi

# ---------------------------------------------------------------- validate
BANDS=$(iw phy "$PHY" info | grep -cE '^[[:space:]]+Band [0-9]')
CH5=$(iw phy "$PHY" info | grep -cE '^[[:space:]]+\* 5[0-9]{3}\.[0-9] MHz')
VHT=$(iw phy "$PHY" info | grep -c 'VHT Capabilities')

info ""
info "bands=$BANDS  5GHz-channels=$CH5  vht=$VHT  phy=$PHY"

if [ "$BANDS" -ge 2 ] && [ "$CH5" -gt 0 ]; then
	info "SUCCESS: 5 GHz band is present."
	info ""
	info "State is not proof on this machine - confirm by actually associating:"
	info "    iwctl station wlan0 scan"
	info "    iwctl station wlan0 get-networks"
	info "    iw dev wlan0 link      # expect freq: 5xxx"
	exit 0
fi

echo "wifi-5ghz-fix: 5 GHz still absent." >&2
echo "  Check: journalctl -k -b | grep brcmfmac" >&2
echo "  Note:  'no clm_blob available' is BENIGN and appears even when 5 GHz works." >&2
echo "  Undo:  sudo $0 --revert" >&2
exit 1
