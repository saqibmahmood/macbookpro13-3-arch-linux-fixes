#!/bin/bash
#
# 5 GHz WiFi fix for MacBookPro13,3 (BCM43602) on Arch.
#
# THREE separate things are required. The NVRAM alone is necessary but NOT sufficient -
# it creates the 5 GHz band, it does not make it reachable.
#
#   1. NVRAM override   -> creates Band 2 at all
#      Without /lib/firmware/brcm/brcmfmac43602-pcie.txt the firmware reports a single
#      2.4 GHz band (BRCMF_C_GET_BANDLIST returns count=1) and brcmfmac never even
#      allocates a 5 GHz band.
#
#   2. Regulatory domain -> makes the band USABLE
#      With ccode=00/regrev=245 in the NVRAM, the firmware's CLM has no usable AE
#      locale: under regdomain AE every 5 GHz channel reads (disabled). Under DE they
#      are enabled at 20 dBm. Because an associated AP's country IE also sets the
#      domain, 5 GHz was only ever enabled WHILE ALREADY ASSOCIATED - and disconnecting
#      to change bands reverted the domain and disabled it. A chicken-and-egg that no
#      amount of NVRAM tuning can solve.
#
#   3. iwd band ranking -> makes iwd actually CHOOSE 5 GHz
#      iwd ignores BandModifier=0.0 band-disabling on this driver, but honours ranking.
#
# Also required, on the ACCESS POINT (this script cannot do it for you):
#   - 5 GHz channel width <= 80 MHz. This card reports
#     "Supported Channel Width: neither 160 nor 80+80" - a 160 MHz AP is unjoinable.
#   - a FIXED non-DFS channel: 36, 40, 44 or 48. Channels 52-140 are marked
#     "no IR, radar detection" and this fullmac driver can never transmit there.
#
# Usage: sudo ./wifi-5ghz-fix.sh [--revert] [--check]

set -u

SRC="$(dirname "$(readlink -f "$0")")/brcmfmac43602-pcie.txt"
DEST=/lib/firmware/brcm/brcmfmac43602-pcie.txt
REGCONF=/etc/conf.d/wireless-regdom
IWDCONF=/etc/iwd/main.conf
REGDOM="${REGDOM:-DE}"     # override: REGDOM=US sudo ./wifi-5ghz-fix.sh
STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo backup)

die()  { echo "wifi-5ghz-fix: $*" >&2; exit 1; }
info() { echo "wifi-5ghz-fix: $*"; }
phy()  { ls /sys/class/ieee80211/ 2>/dev/null | head -1; }

# ---------------------------------------------------------------- check mode
check() {
	local rc=0 p; p=$(phy)
	echo "--- 1. NVRAM override"
	[ -f "$DEST" ] && echo "  present" || { echo "  MISSING - no 5 GHz band at all"; rc=1; }
	echo "--- 2. regulatory"
	echo "  configured: $(grep -h '^WIRELESS_REGDOM' $REGCONF 2>/dev/null || echo unset)"
	echo "  active    : $(iw reg get 2>/dev/null | sed -n 2p)"
	local ch; ch=$(iw phy "$p" info 2>/dev/null | grep -E '^[[:space:]]+\* 5220\.0 MHz' | head -1 | sed 's/^[[:space:]]*//')
	echo "  ch44      : $ch"
	case "$ch" in *disabled*|"") echo "  ^ 5 GHz NOT usable"; rc=1 ;; esac
	echo "--- 3. iwd ranking"
	if grep -qs 'BandModifier5GHz' "$IWDCONF"; then
		echo "  set: $(grep -h 'BandModifier' $IWDCONF | tr '\n' ' ')"
	else
		echo "  NOT set - iwd will prefer 2.4 GHz"; rc=1
	fi
	echo "--- result"
	local f; f=$(iw dev wlan0 link 2>/dev/null | awk '/freq:/{print $2}')
	case "$f" in
		5*) echo "  associated on 5 GHz ($f MHz, $(iw dev wlan0 link | awk '/rx bitrate/{print $3" "$4}'))" ;;
		2*) echo "  associated on 2.4 GHz ($f MHz) - 5 GHz available but not selected"; rc=1 ;;
		*)  echo "  not associated"; rc=1 ;;
	esac
	return $rc
}
[ "${1:-}" = "--check" ] && { check; exit $?; }

[ "$(id -u)" -eq 0 ] || die "must be run as root (sudo $0)"

# ---------------------------------------------------------------- prerequisites
missing=""
command -v iw       >/dev/null 2>&1 || missing="$missing iw"
command -v modprobe >/dev/null 2>&1 || missing="$missing kmod"
[ -e /lib/firmware/brcm/brcmfmac43602-pcie.bin ] || \
[ -e /lib/firmware/brcm/brcmfmac43602-pcie.bin.zst ] || missing="$missing linux-firmware-broadcom"
if [ -n "$missing" ]; then
	echo "wifi-5ghz-fix: missing prerequisites:$missing" >&2
	echo "  sudo pacman -S --needed$missing" >&2
	exit 1
fi

reload() {
	info "reloading brcmfmac (WiFi drops ~20s) ..."
	modprobe -r brcmfmac_wcc 2>/dev/null
	modprobe -r brcmfmac 2>/dev/null
	sleep 2
	modprobe brcmfmac || die "modprobe brcmfmac failed"
	for _ in $(seq 1 30); do [ -n "$(phy)" ] && break; sleep 1; done
	sleep 4
}

# ---------------------------------------------------------------- revert
if [ "${1:-}" = "--revert" ]; then
	[ -e "$DEST" ] && { mv -v "$DEST" "$DEST.disabled.$STAMP"; }
	ls "$REGCONF".bak.* >/dev/null 2>&1 && cp -a "$(ls -t $REGCONF.bak.* | head -1)" "$REGCONF" \
		&& info "restored $REGCONF"
	ls "$IWDCONF".bak.* >/dev/null 2>&1 && cp -a "$(ls -t $IWDCONF.bak.* | head -1)" "$IWDCONF" \
		|| rm -f "$IWDCONF"
	reload
	systemctl restart iwd 2>/dev/null
	info "reverted - 5 GHz will be gone again."
	exit 0
fi

# ---------------------------------------------------------------- sanity
grep -qi "MacBookPro13,3" /sys/class/dmi/id/product_name 2>/dev/null || {
	info "WARNING: not a MacBookPro13,3. This NVRAM is board-specific"
	info "         (boardtype=0x61b, boardrev=0x1421)."
	read -r -p "Continue anyway? [y/N] " r; [ "$r" = y ] || [ "$r" = Y ] || exit 1
}
lspci -nn 2>/dev/null | grep -q "14e4:43ba" || info "WARNING: BCM43602 not found on PCI"

[ -f "$SRC" ] || die "missing payload: $SRC"
grep -q '^aa5g=7'          "$SRC" || die "$SRC has no aa5g=7 - wrong file"
grep -q '^boardtype=0x61b' "$SRC" || die "$SRC is not the 0x61b board config"

if [ -e "$DEST" ] && owner=$(pacman -Qo "$DEST" 2>/dev/null); then
	die "REFUSING to overwrite $DEST - owned by: $owner"
fi

# ---------------------------------------------------------------- 1. NVRAM
if [ -e "$DEST" ] && cmp -s "$SRC" "$DEST"; then
	info "1/3 NVRAM already current"
else
	[ -e "$DEST" ] && cp -a "$DEST" "$DEST.disabled.$STAMP"
	info "1/3 installing NVRAM -> $DEST (md5 $(md5sum "$SRC" | cut -c1-12))"
	install -m 0644 -o root -g root "$SRC" "$DEST" || die "install failed"
fi

# ---------------------------------------------------------------- 2. regulatory
# Applied at boot by /usr/lib/udev/rules.d/85-regulatory.rules.
if grep -qs "^WIRELESS_REGDOM=\"$REGDOM\"" "$REGCONF"; then
	info "2/3 regdomain already $REGDOM"
else
	[ -f "$REGCONF" ] && cp -a "$REGCONF" "$REGCONF.bak.$STAMP"
	if grep -qs '^WIRELESS_REGDOM=' "$REGCONF"; then
		sed -i "s|^WIRELESS_REGDOM=.*|WIRELESS_REGDOM=\"$REGDOM\"|" "$REGCONF"
	else
		echo "WIRELESS_REGDOM=\"$REGDOM\"" >> "$REGCONF"
	fi
	# anchor the grep: the stock file carries ~190 commented WIRELESS_REGDOM lines
	prev=$(grep -h '^WIRELESS_REGDOM=' "$REGCONF.bak.$STAMP" 2>/dev/null | head -1)
	info "2/3 regdomain -> $REGDOM (was ${prev:-unset})"
fi
iw reg set "$REGDOM" 2>/dev/null

# ---------------------------------------------------------------- 3. iwd ranking
mkdir -p /etc/iwd
[ -f "$IWDCONF" ] && ! grep -q 'BandModifier5GHz' "$IWDCONF" && cp -a "$IWDCONF" "$IWDCONF.bak.$STAMP"
if ! grep -qs 'BandModifier5GHz' "$IWDCONF"; then
	printf '[Rank]\nBandModifier5GHz=10.0\nBandModifier2_4GHz=0.05\n' > "$IWDCONF"
	info "3/3 iwd [Rank] set to prefer 5 GHz"
else
	info "3/3 iwd [Rank] already set"
fi

# ---------------------------------------------------------------- apply + verify
reload
iw reg set "$REGDOM" 2>/dev/null
systemctl restart iwd 2>/dev/null
sleep 8

PHY=$(phy)
[ -n "$PHY" ] || { info "NO phy came back - auto-reverting"; rm -f "$DEST"; reload; die "reverted"; }

info "waiting for association (up to 60s) ..."
for _ in $(seq 1 20); do
	F=$(iw dev wlan0 link 2>/dev/null | awk '/freq:/{print $2}')
	[ "${F#5}" != "$F" ] && break
	sleep 3
done

echo
check
RC=$?
echo
if [ "$RC" -eq 0 ]; then
	info "SUCCESS - associated on 5 GHz."
	info "Survives reboot: NVRAM is unowned, regdomain via 85-regulatory.rules, iwd config in /etc."
else
	info "5 GHz not selected yet. If the AP is on a DFS channel (52-140) or 160 MHz"
	info "width, this card cannot use it - see README.md. Undo: sudo $0 --revert"
fi
exit $RC
