#!/bin/sh
# MIWIFI_DISABLE_DFS_V3: Strictly target wifi2 (QCN9024 160MHz DFS radio) ONLY.
# IMPORTANT STABILITY NOTE:
# Do NOT set qca_ol module parameter dfs_disable=1 and do NOT run radartool disable,
# keeping both soc0 (IPQ8074 Q6) and soc1 (QCN9024 MHI) in 100% stock dfs_offload=1 firmware state.

TARGET="/lib/wifi/qcawificfg80211.sh"
ROM_SRC="/rom/lib/wifi/qcawificfg80211.sh"

apply_wifi2_dfs_off() {
    [ -d "/sys/class/net/wifi2" ] || return 0
    [ -x /usr/sbin/radartool ] || return 0
    local ig=$(uci -q get wireless.wifi2.ignorecac)
    local un=$(uci -q get wireless.wifi2.usenol)
    [ -z "$ig" ] && ig=1
    [ -z "$un" ] && un=2
    /usr/sbin/radartool -n -i wifi2 enable >/dev/null 2>&1 || true
    /usr/sbin/radartool -n -i wifi2 ignorecac "$ig" >/dev/null 2>&1
    /usr/sbin/radartool -n -i wifi2 usenol "$un" >/dev/null 2>&1
    /usr/sbin/radartool -n -i wifi2 setnoltimeout 1 >/dev/null 2>&1
}

guard_wifi2_160m() {
    [ -d "/sys/class/net/wl2" ] || return 0
    local disabled=$(uci -q get wireless.wifi2.disabled)
    [ "$disabled" = "1" ] && return 0
    local bw=$(uci -q get wireless.wifi2.bw)
    # Only enforce 160MHz when wifi2 is configured for auto (0) or 160MHz
    if [ -z "$bw" ] || [ "$bw" = "0" ] || [ "$bw" = "160" ]; then
        local cur_mode=$(/usr/sbin/cfg80211tool wl2 get_mode 2>/dev/null | awk -F: '{print $2}')
        case "$cur_mode" in
            *80|*40|*20)
                apply_wifi2_dfs_off
                /usr/sbin/cfg80211tool wl2 mode 11AHE160 >/dev/null 2>&1 || true
                /usr/sbin/iwconfig wl2 channel 44 >/dev/null 2>&1 || true
                ;;
        esac
    fi
}

if [ "$1" = "--guard" ]; then
    guard_wifi2_160m
    exit 0
fi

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

# Ensure cron 1-minute lightweight 160MHz guard is registered (recovers secondary-segment radar downgrade in-place)
if [ -f /etc/crontabs/root ] && ! grep -q "disable_dfs_cac.sh --guard" /etc/crontabs/root 2>/dev/null; then
    echo "* * * * * /data/disable_dfs_cac.sh --guard >/dev/null 2>&1" >> /etc/crontabs/root
    /etc/init.d/cron reload >/dev/null 2>&1 || true
fi

apply_wifi2_dfs_off
guard_wifi2_160m
