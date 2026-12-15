#!/bin/sh
# One-click uninstaller / rollback to stock DFS CAC, radar avoidance & 802.11d Country IE behavior
set -e

echo "[1/4] Restoring original /lib/wifi/qcawificfg80211.sh from /rom ..."
if [ -f /rom/lib/wifi/qcawificfg80211.sh ]; then
    cp -a /rom/lib/wifi/qcawificfg80211.sh /lib/wifi/qcawificfg80211.sh
    chmod 0644 /lib/wifi/qcawificfg80211.sh
fi

echo "[2/4] Cleaning up UCI wireless & firewall hooks ..."
uci -q delete wireless.wifi2.regdomain || true
uci -q delete wireless.wifi2.ignorecac || true
uci -q delete wireless.wifi2.usenol || true
uci -q delete wireless.wifi2.dfs_detect_disable || true

idx=0
while uci -q get "wireless.@wifi-iface[$idx]" >/dev/null 2>&1; do
    if [ "$(uci -q get "wireless.@wifi-iface[$idx].device")" = "wifi2" ]; then
        uci -q delete "wireless.@wifi-iface[$idx].countryie" || true
        uci -q delete "wireless.@wifi-iface[$idx].vap_contryie" || true
    fi
    idx=$((idx + 1))
done
uci commit wireless

uci -q delete firewall.disable_dfs_cac || true
uci commit firewall

if [ -f /data/auto_start.sh ]; then
    sed -i '/disable_dfs_cac\.sh/d' /data/auto_start.sh
fi
if [ -f /etc/crontabs/root ]; then
    sed -i '/disable_dfs_cac\.sh/d' /etc/crontabs/root
    /etc/init.d/cron reload >/dev/null 2>&1 || true
fi
rm -f /data/disable_dfs_cac.sh

echo "[3/4] Restoring runtime kernel DFS parameters ..."
if [ -w /sys/module/qca_ol/parameters/dfs_disable ]; then
    echo 0 > /sys/module/qca_ol/parameters/dfs_disable 2>/dev/null || true
fi
if [ -x /usr/sbin/radartool ]; then
    for r in wifi0 wifi2; do
        [ -d "/sys/class/net/$r" ] || continue
        /usr/sbin/radartool -n -i "$r" ignorecac 0 >/dev/null 2>&1 || true
        /usr/sbin/radartool -n -i "$r" enable >/dev/null 2>&1 || true
        /usr/sbin/radartool -n -i "$r" usenol 1 >/dev/null 2>&1 || true
        /usr/sbin/radartool -n -i "$r" setnoltimeout 1800 >/dev/null 2>&1 || true
    done
fi

sync

echo "[4/4] Reloading wifi2 in background (note: stock CN regdomain & 60s+ DFS CAC wait will resume) ..."
( trap '' HUP; sleep 1; /sbin/wifi reload_legacy wifi2 >/dev/null 2>&1 ) >/dev/null 2>&1 </dev/null &

echo "[OK] Restored stock DFS CAC configuration."
