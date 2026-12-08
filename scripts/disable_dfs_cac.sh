#!/bin/sh
# MIWIFI_DISABLE_DFS_V3: Strictly target wifi2 (QCN9024 160MHz DFS radio) ONLY.
# IMPORTANT STABILITY NOTE:
# Do NOT set qca_ol module parameter dfs_disable=1 and do NOT run radartool disable on wifi0 (soc0 IPQ8074 Q6),
# otherwise soc0 WCSS firmware triggers a TARGET ASSERTED kernel panic after ~22.7 minutes (1363s) of uptime.

TARGET="/lib/wifi/qcawificfg80211.sh"
ROM_SRC="/rom/lib/wifi/qcawificfg80211.sh"

apply_wifi2_dfs_off() {
    [ -d "/sys/class/net/wifi2" ] || return 0
    [ -x /usr/sbin/radartool ] || return 0
    local ig=$(uci -q get wireless.wifi2.ignorecac)
    local un=$(uci -q get wireless.wifi2.usenol)
    [ -z "$ig" ] && ig=1
    [ -z "$un" ] && un=2
    /usr/sbin/radartool -n -i wifi2 ignorecac "$ig" >/dev/null 2>&1
    /usr/sbin/radartool -n -i wifi2 usenol "$un" >/dev/null 2>&1
    /usr/sbin/radartool -n -i wifi2 setnoltimeout 1 >/dev/null 2>&1
}

# Keep qca_ol module parameter dfs_disable at stock 0 to preserve soc0 Q6 WCSS stability
if [ -w /sys/module/qca_ol/parameters/dfs_disable ]; then
    echo 0 > /sys/module/qca_ol/parameters/dfs_disable 2>/dev/null || true
fi

# Patch cleanly from pristine /rom/lib/wifi/qcawificfg80211.sh if V3 is not active
if [ -f "$ROM_SRC" ] && ! grep -q "MIWIFI_DISABLE_DFS_V3" "$TARGET" 2>/dev/null; then
    awk '
    /if \[ -z "\$vifs_name" \]; then/ && !vif_patched {
        print "\t# MIWIFI_DISABLE_DFS_V3: skip DFS CAC and disable NOL/CSA channel switch on wifi2 (QCN9024) ONLY"
        print "\tif [ \"x$phy\" = \"xwifi2\" ] && [ -x /usr/sbin/radartool ]; then"
        print "\t\tconfig_get ignorecac \"$device\" ignorecac 1"
        print "\t\tconfig_get usenol \"$device\" usenol 2"
        print "\t\t/usr/sbin/radartool -n -i wifi2 ignorecac \"$ignorecac\" >/dev/null 2>&1"
        print "\t\t/usr/sbin/radartool -n -i wifi2 usenol \"$usenol\" >/dev/null 2>&1"
        print "\t\t/usr/sbin/radartool -n -i wifi2 setnoltimeout 1 >/dev/null 2>&1"
        print "\tfi"
        vif_patched=1
    }
    /ifconfig "\$phy" up/ && vif_patched == 1 {
        print $0
        print "\t\tif [ \"x$phy\" = \"xwifi2\" ] && [ -x /usr/sbin/radartool ]; then"
        print "\t\t\t/usr/sbin/radartool -n -i wifi2 ignorecac \"$ignorecac\" >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i wifi2 usenol \"$usenol\" >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i wifi2 setnoltimeout 1 >/dev/null 2>&1"
        print "\t\t\t( sleep 6; /usr/sbin/radartool -n -i wifi2 usenol \"$usenol\" >/dev/null 2>&1 ) >/dev/null 2>&1 </dev/null &"
        print "\t\tfi"
        vif_patched=2
        next
    }
    { print $0 }
    ' "$ROM_SRC" > "${TARGET}.tmp"

    if sh -n "${TARGET}.tmp" 2>/dev/null && grep -q "MIWIFI_DISABLE_DFS_V3" "${TARGET}.tmp"; then
        chmod 0644 "${TARGET}.tmp"
        mv "${TARGET}.tmp" "$TARGET"
    else
        rm -f "${TARGET}.tmp"
        exit 1
    fi
fi

apply_wifi2_dfs_off
