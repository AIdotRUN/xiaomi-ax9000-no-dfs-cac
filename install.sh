#!/bin/sh
# One-click installer for Xiaomi AX9000 DFS CAC, Runtime Radar/CSA & 802.11d LAR Clamp Remover (V6)
set -e

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
SRC_SCRIPT="${SCRIPT_DIR}/scripts/disable_dfs_cac.sh"
DEST_SCRIPT="/data/disable_dfs_cac.sh"

if [ ! -f "/rom/lib/wifi/qcawificfg80211.sh" ] || [ ! -x "/usr/sbin/radartool" ]; then
    echo "[ERROR] Unsupported firmware: /rom/lib/wifi/qcawificfg80211.sh or /usr/sbin/radartool not found." >&2
    exit 1
fi

if [ ! -f "$SRC_SCRIPT" ]; then
    echo "[ERROR] Missing $SRC_SCRIPT" >&2
    exit 1
fi

echo "[1/5] Backing up original qcawificfg80211.sh to /data/qcawificfg80211.sh.orig ..."
[ -f /data/qcawificfg80211.sh.orig ] || cp -a /rom/lib/wifi/qcawificfg80211.sh /data/qcawificfg80211.sh.orig

echo "[2/5] Writing UCI wireless parameters strictly for wifi2 & its VAPs (regdomain=89, countryie=0) ..."
uci -q delete wireless.wifi2.dfs_detect_disable || true
uci -q delete wireless.wifi0.regdomain || true
uci -q delete wireless.wifi0.ignorecac || true
uci -q delete wireless.wifi0.usenol || true
uci -q delete wireless.wifi0.dfs_detect_disable || true
uci set wireless.wifi2.regdomain='89'
uci set wireless.wifi2.ignorecac='1'
uci set wireless.wifi2.usenol='0'

idx=0
while uci -q get "wireless.@wifi-iface[$idx]" >/dev/null 2>&1; do
    if [ "$(uci -q get "wireless.@wifi-iface[$idx].device")" = "wifi2" ]; then
        uci set "wireless.@wifi-iface[$idx].countryie=0"
        uci set "wireless.@wifi-iface[$idx].vap_contryie=0"
    fi
    idx=$((idx + 1))
done
uci commit wireless

echo "[3/5] Installing $DEST_SCRIPT and patching /lib/wifi/qcawificfg80211.sh (V6) ..."
cp "$SRC_SCRIPT" "$DEST_SCRIPT"
chmod +x "$DEST_SCRIPT"
"$DEST_SCRIPT"
sh -n /lib/wifi/qcawificfg80211.sh

echo "[4/5] Registering early-boot self-healing hooks (S19firewall + /data/auto_start.sh) ..."
uci set firewall.disable_dfs_cac='include'
uci set firewall.disable_dfs_cac.type='script'
uci set firewall.disable_dfs_cac.path='/data/disable_dfs_cac.sh'
uci set firewall.disable_dfs_cac.enabled='1'
uci commit firewall

if [ -f /data/auto_start.sh ]; then
    if ! grep -q "disable_dfs_cac.sh" /data/auto_start.sh 2>/dev/null; then
        echo "" >> /data/auto_start.sh
        echo "/data/disable_dfs_cac.sh >/dev/null 2>&1" >> /data/auto_start.sh
    fi
    chmod +x /data/auto_start.sh
fi

sync

echo "[5/5] Reloading wifi2 in background (HUP-safe) ..."
( trap '' HUP; sleep 1; /sbin/wifi reload_legacy wifi2 >/dev/null 2>&1 ) >/dev/null 2>&1 </dev/null &

echo "[OK] Installed V6! Wait ~6 seconds for wifi2 (11AHE160, dfsdomain=0, countryie=0) to come up cleanly."
