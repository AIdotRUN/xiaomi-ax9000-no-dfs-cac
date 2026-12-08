#!/bin/sh
# MIWIFI_DISABLE_DFS_V2: Disable both boot/reload DFS CAC and runtime radar detection/NOL/CSA backoff
# Target device: Xiaomi AX9000 (Rooted stock QSDK / OpenWrt 18.06 firmware, IPQ8074 + QCN9024)

TARGET="/lib/wifi/qcawificfg80211.sh"
ROM_SRC="/rom/lib/wifi/qcawificfg80211.sh"

apply_radio_dfs_off() {
    local phy="$1"
    [ -d "/sys/class/net/$phy" ] || return 0
    [ -x /usr/sbin/radartool ] || return 0
    /usr/sbin/radartool -n -i "$phy" ignorecac 1 >/dev/null 2>&1
    /usr/sbin/radartool -n -i "$phy" disable >/dev/null 2>&1
    /usr/sbin/radartool -n -i "$phy" usenol 2 >/dev/null 2>&1
    /usr/sbin/radartool -n -i "$phy" setnoltimeout 1 >/dev/null 2>&1
}

# 1. Disable offload phyerr radar reporting in qca_ol module if already loaded
if [ -w /sys/module/qca_ol/parameters/dfs_disable ]; then
    echo 1 > /sys/module/qca_ol/parameters/dfs_disable 2>/dev/null || true
fi

# 2. Ensure /lib/wifi/qcawificfg80211.sh has V2 patch (boot CAC + runtime radar backoff disabled)
if [ -f "$ROM_SRC" ] && ! grep -q "MIWIFI_DISABLE_DFS_V2" "$TARGET" 2>/dev/null; then
    awk '
    /update_ini_file cfg80211_config "1"/ && !ol_patched {
        print $0
        print "\t# MIWIFI_DISABLE_DFS_V2: disable offload DFS phyerr radar detection at module load"
        print "\tconfig_get dfs_disable qcawifi dfs_disable 1"
        print "\t[ -n \"$dfs_disable\" ] && append ol_args \"dfs_disable=$dfs_disable\""
        ol_patched=1
        next
    }
    /if \[ -z "\$vifs_name" \]; then/ && !vif_patched {
        print "\t# MIWIFI_DISABLE_DFS_V2: disable boot CAC + runtime radar detection + NOL/CSA backoff"
        print "\tif [ \"$bdmode\" = \"5G\" ]; then"
        print "\t\tconfig_get ignorecac \"$device\" ignorecac 1"
        print "\t\tconfig_get usenol \"$device\" usenol 2"
        print "\t\tconfig_get dfs_detect_disable \"$device\" dfs_detect_disable 1"
        print "\t\t[ -w /sys/module/qca_ol/parameters/dfs_disable ] && echo \"$dfs_detect_disable\" > /sys/module/qca_ol/parameters/dfs_disable 2>/dev/null"
        print "\t\tif [ -x /usr/sbin/radartool ]; then"
        print "\t\t\t/usr/sbin/radartool -n -i \"$phy\" ignorecac \"$ignorecac\" >/dev/null 2>&1"
        print "\t\t\t[ \"$dfs_detect_disable\" = \"1\" ] && /usr/sbin/radartool -n -i \"$phy\" disable >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i \"$phy\" usenol \"$usenol\" >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i \"$phy\" setnoltimeout 1 >/dev/null 2>&1"
        print "\t\tfi"
        print "\tfi"
        vif_patched=1
    }
    /ifconfig "\$phy" up/ && vif_patched == 1 {
        print $0
        print "\t\tif [ \"$bdmode\" = \"5G\" ] && [ -x /usr/sbin/radartool ]; then"
        print "\t\t\t/usr/sbin/radartool -n -i \"$phy\" ignorecac \"$ignorecac\" >/dev/null 2>&1"
        print "\t\t\t[ \"$dfs_detect_disable\" = \"1\" ] && /usr/sbin/radartool -n -i \"$phy\" disable >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i \"$phy\" usenol \"$usenol\" >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i \"$phy\" setnoltimeout 1 >/dev/null 2>&1"
        print "\t\t\t( sleep 6; /usr/sbin/radartool -n -i \"$phy\" disable >/dev/null 2>&1; /usr/sbin/radartool -n -i \"$phy\" usenol \"$usenol\" >/dev/null 2>&1 ) >/dev/null 2>&1 </dev/null &"
        print "\t\tfi"
        vif_patched=2
        next
    }
    { print $0 }
    ' "$ROM_SRC" > "${TARGET}.tmp"

    if sh -n "${TARGET}.tmp" 2>/dev/null && grep -q "MIWIFI_DISABLE_DFS_V2" "${TARGET}.tmp"; then
        chmod 0644 "${TARGET}.tmp"
        mv "${TARGET}.tmp" "$TARGET"
    else
        rm -f "${TARGET}.tmp"
        exit 1
    fi
fi

# 3. Apply immediately to active 5GHz radios unless explicitly opted out via UCI
for r in wifi0 wifi2; do
    ig=$(uci -q get wireless.${r}.dfs_detect_disable)
    [ "$ig" = "0" ] && continue
    apply_radio_dfs_off "$r"
done
