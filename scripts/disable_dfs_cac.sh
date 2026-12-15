#!/bin/sh
# MIWIFI_DISABLE_DFS_V6: Strictly target wifi2 (QCN9024 PCIe 160MHz radio) ONLY.
# - regdomain 89 : switch wifi2 to QCA APL non-DFS 160MHz domain (channels 36-64 enabled, VHT160/11AHE160 4.8039 Gb/s, get_dfsdomain=0).
#                  Eliminates 62s boot CAC_START AND eliminates runtime RADAR_DETECT / "Beginning CSA" same-channel stalls.
# - countryie 0  : disable 802.11d Country IE broadcast ("BH") on all wifi2 VAPs (including hidden Mesh backhaul VAPs) while keeping kernel regdomain 89,
#                  preventing Intel Wi-Fi LAR CN<->BH switching and 12 dBm client TX power clamp.
# - ignorecac 1 + usenol 0 + dfstime 0 : defense-in-depth fallback against CAC wait & HE160->HE80 drop if regdomain is ever overridden.
# - Never set qca_ol dfs_disable=1 and never touch wifi0/wifi1 (soc0 IPQ8074 Q6), preserving 100% stock dfs_offload=1 firmware stability.

TARGET="/lib/wifi/qcawificfg80211.sh"
ROM_SRC="/rom/lib/wifi/qcawificfg80211.sh"

apply_wifi2_dfs_off() {
    [ -d "/sys/class/net/wifi2" ] || return 0
    if [ -x /usr/sbin/radartool ]; then
        local ig=$(uci -q get wireless.wifi2.ignorecac)
        local un=$(uci -q get wireless.wifi2.usenol)
        [ -z "$ig" ] && ig=1
        [ -z "$un" ] && un=0
        /usr/sbin/radartool -n -i wifi2 ignorecac "$ig" >/dev/null 2>&1
        /usr/sbin/radartool -n -i wifi2 usenol "$un" >/dev/null 2>&1
        /usr/sbin/radartool -n -i wifi2 dfstime 0 >/dev/null 2>&1
        /usr/sbin/radartool -n -i wifi2 setnoltimeout 1 >/dev/null 2>&1
    fi
    if [ -x /usr/sbin/cfg80211tool ]; then
        for pfile in /sys/class/net/wl*/parent; do
            [ -f "$pfile" ] || continue
            if [ "$(cat "$pfile" 2>/dev/null)" = "wifi2" ]; then
                local vap="${pfile%/parent}"
                vap="${vap##*/}"
                local cur_cie=$(/usr/sbin/cfg80211tool "$vap" get_countryie 2>/dev/null | awk -F: '{print $2}' | tr -d ' \r\n')
                if [ -n "$cur_cie" ] && [ "$cur_cie" != "0" ]; then
                    /usr/sbin/cfg80211tool "$vap" countryie 0 >/dev/null 2>&1
                    /usr/sbin/cfg80211tool "$vap" vap_countryie 0 >/dev/null 2>&1 || true
                    /usr/sbin/cfg80211tool "$vap" vap_contryie 0 >/dev/null 2>&1 || true
                fi
            fi
        done
    fi
}

# Keep qca_ol module parameter dfs_disable at stock 0 to preserve soc0 Q6 WCSS stability
if [ -w /sys/module/qca_ol/parameters/dfs_disable ]; then
    echo 0 > /sys/module/qca_ol/parameters/dfs_disable 2>/dev/null || true
fi

# Patch cleanly from pristine /rom/lib/wifi/qcawificfg80211.sh if V6 is not active
if [ -f "$ROM_SRC" ] && ! grep -q "MIWIFI_DISABLE_DFS_V6" "$TARGET" 2>/dev/null; then
    awk '
    /config_get regdomain "\$device" regdomain/ && !reg_patched {
        print "\t# MIWIFI_DISABLE_DFS_V6: default wifi2 (QCN9024) to non-DFS 160MHz regdomain 89 (dfsdomain=0, channels 36-64 11AHE160)"
        print "\tif [ \"x$phy\" = \"xwifi2\" ]; then"
        print "\t\tconfig_get regdomain \"$device\" regdomain 89"
        print "\telse"
        print "\t\tconfig_get regdomain \"$device\" regdomain"
        print "\tfi"
        reg_patched=1
        next
    }
    /if \[ -z "\$vifs_name" \]; then/ && !vif_patched {
        print "\t# MIWIFI_DISABLE_DFS_V6: defense-in-depth CAC skip & 160MHz lock on wifi2 (QCN9024) ONLY"
        print "\tif [ \"x$phy\" = \"xwifi2\" ] && [ -x /usr/sbin/radartool ]; then"
        print "\t\tconfig_get ignorecac \"$device\" ignorecac 1"
        print "\t\tconfig_get usenol \"$device\" usenol 0"
        print "\t\t/usr/sbin/radartool -n -i wifi2 ignorecac \"$ignorecac\" >/dev/null 2>&1"
        print "\t\t/usr/sbin/radartool -n -i wifi2 usenol \"$usenol\" >/dev/null 2>&1"
        print "\t\t/usr/sbin/radartool -n -i wifi2 dfstime 0 >/dev/null 2>&1"
        print "\t\t/usr/sbin/radartool -n -i wifi2 setnoltimeout 1 >/dev/null 2>&1"
        print "\tfi"
        vif_patched=1
    }
    /ifconfig "\$phy" up/ && vif_patched == 1 {
        print $0
        print "\t\tif [ \"x$phy\" = \"xwifi2\" ] && [ -x /usr/sbin/radartool ]; then"
        print "\t\t\t/usr/sbin/radartool -n -i wifi2 ignorecac \"$ignorecac\" >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i wifi2 usenol \"$usenol\" >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i wifi2 dfstime 0 >/dev/null 2>&1"
        print "\t\t\t/usr/sbin/radartool -n -i wifi2 setnoltimeout 1 >/dev/null 2>&1"
        print "\t\t\t( sleep 6; /usr/sbin/radartool -n -i wifi2 usenol \"$usenol\" >/dev/null 2>&1; /usr/sbin/radartool -n -i wifi2 dfstime 0 >/dev/null 2>&1 ) >/dev/null 2>&1 </dev/null &"
        print "\t\tfi"
        vif_patched=2
        next
    }
    /config_get_bool countryie "\$vif" countryie 1/ && !cie_patched {
        print "\t\t# MIWIFI_DISABLE_DFS_V6: disable 802.11d Country IE broadcast on wifi2 VAPs to prevent Intel LAR BH/CN clamp"
        print "\t\tif [ \"x$phy\" = \"xwifi2\" ]; then"
        print "\t\t\tconfig_get_bool countryie \"$vif\" countryie 0"
        print "\t\telse"
        print "\t\t\tconfig_get_bool countryie \"$vif\" countryie 1"
        print "\t\tfi"
        cie_patched=1
        next
    }
    /config_get_bool vap_contryie "\$vif" vap_contryie 1/ && !vcie_patched {
        print "\t\tif [ \"x$phy\" = \"xwifi2\" ]; then"
        print "\t\t\tconfig_get_bool vap_contryie \"$vif\" vap_contryie 0"
        print "\t\telse"
        print "\t\t\tconfig_get_bool vap_contryie \"$vif\" vap_contryie 1"
        print "\t\tfi"
        vcie_patched=1
        next
    }
    { print $0 }
    ' "$ROM_SRC" > "${TARGET}.tmp"

    if sh -n "${TARGET}.tmp" 2>/dev/null && grep -q "MIWIFI_DISABLE_DFS_V6" "${TARGET}.tmp"; then
        chmod 0644 "${TARGET}.tmp"
        mv "${TARGET}.tmp" "$TARGET"
    else
        rm -f "${TARGET}.tmp"
        exit 1
    fi
fi

apply_wifi2_dfs_off
