# xiaomi-ax9000-no-dfs-cac

针对已开启 SSH / Root 的 **小米路由器 AX9000**（原厂 QSDK / OpenWrt 18.06 固件，IPQ8074 + QCN9024），在不牺牲 **4×4 160MHz（4804 Mbps）** 满血无线速率的前提下，从高通无线驱动底层直接去除：

1. **开机 / 重载 Wi-Fi 时的 DFS CAC 静默等待**（原厂固定阻塞 60s+，实测去除后仅需 ~7s 即可发出 160MHz 信号）；
2. **运行期 NOL / CSA 信道频宽退避逻辑**（防止误触发雷达退避导致 160MHz 掉回 80MHz 或跳信道）。

---

## 一、背景与根因分析

小米 AX9000 的 5G 电竞频段由独立 PCIe 芯片 **QCN9024**（接口名 `wifi2` / `wl2`）负责，支持 `4×4 11AHE160`（物理协商速率 **4.8039 Gb/s**）。

在 `CN` 国家码下，5G 低频段唯一可用的连续 160MHz 信道块横跨 **36–64 信道**（主信道通常落在 36–48，中心信道 50 / `5250 MHz`），其高半段必然覆盖 **52–64（5260–5320 MHz）DFS 雷达信道**。

通过分析原厂内核日志（`dmesg`）与 `/lib/wifi/qcawificfg80211.sh` 启动链路可见：
* **开机等待久**：每次开机或无线重载时，`wl2` 的 ACS 自动选频仅耗时约 **2.5 秒**，随后立即进入 `dfs CAC_START` 静默监听期，强制等待 **62.1 秒**后才开始广播 SSID：
  ```text
  [   17.004] ieee80211_autoselect_infra_bss_channel: ACS started
  [   19.533] vap-0(wl2): ACS result PCH 40 freq 5200, SCH 44 freq 5220, hw_mode 2 chwidth 160, vht_seg0 50 freq 5250
  [   19.617] ieee80211_dfs_deliver_event: dfs CAC_START event delivered on chan freq 5180..5320.
  [   81.643] dfs_process_cac_completion: cac expired, chan 5200
  [   81.644] ieee80211_dfs_deliver_event: dfs CAC_COMPLETED event delivered on chan freq 5180..5320.
  ```
* **运行期掉频宽**：运行过程中一旦射频环境出现干扰导致 DFS 误报，驱动会将 52–64 子信道拉入 **NOL（Non-Occupancy List，默认封禁 1800 秒）** 并下发 **CSA（Channel Switch Announcement）**，将 `11AHE160`（4804 Mbps）降级为 `11AHE80`（2402 Mbps）。
* **常见误区**：若仅在 `/etc/rc.local`（`S95done`）中执行 `radartool`，由于网络与无线服务在 `S20network` 阶段早已启动并阻塞在 CAC 流程中，开机加速完全不会生效。

---

## 二、技术方案与实测踩坑记录（V3 稳定版）

### 1. 仅针对 `wifi2`（QCN9024）的驱动层精准控制
本方案**不改低频宽、不锁 80MHz 非 DFS 信道、不降低发射功率**，严格限定仅在 `phy = wifi2`（QCN9024 独立 160MHz 射频）拉起时介入：

| 层级 | 指令 / 参数 | 作用说明 |
| :--- | :--- | :--- |
| **开机/重载 CAC** | `radartool -n -i wifi2 ignorecac 1` | 将 `wifi2` 的 `ignore_cac` 置为 `0x1`，ACS 选频结束后直接跳过 62s `CAC_START`，立即发射 160MHz 信号 |
| **禁用 NOL 与 CSA 退避** | `radartool -n -i wifi2 usenol 2` | 关闭 Non-Occupancy List（`Use NOL: no`），并设为 **`No Channel Switch announcement`**（不发 CSA 帧、不跳信道）；在射频 `UP` 与进入 `RUN` 状态 6 秒后双重断言 |
| **NOL 超时兜底** | `radartool -n -i wifi2 setnoltimeout 1` | 将默认 1800 秒的 NOL 封禁超时压缩至 `1` 秒兜底 |
| **副 80MHz 段频宽无感巡检** | `cfg80211tool wl2 mode 11AHE160` + `chwidth 3` | QCN9024 固件在副 80MHz 段（52–64）硬卸载命中脉冲时可能先缩至 `HE80`；由于 NOL 1 秒即过期，`--guard` 巡检会在不断连终端的前提下原地无感切回 `11AHE160`（`4.8039 Gb/s`） |

### 2. 关键踩坑记录（切勿修改 `qca_ol` 全局 `dfs_disable` 或操作 `wifi0`）
在 AX9000 混合架构（`soc0` 为 IPQ8074 内置 AHB Q6 射频 `wifi0`/`wifi1`，`soc1` 为 PCIe 挂载的 QCN9024 `wifi2`）实测发现：
* 若向 `qca_ol.ko` 传入全局模块参数 `dfs_disable=1`（导致 `dfs_offload=0`）或对内置非 DFS 射频 `wifi0`（`soc0`）执行 `radartool disable`，IPQ8074 内置 Q6 WCSS 固件会在运行约 **22 分 44 秒（1363 秒）** 后固定触发 `[soc0]: XXX TARGET ASSERTED XXX`（`ol_ath_wifi_ssr`）并引发整机 Kernel Panic 重启。
* **V3 方案**保持 `qca_ol` 模块参数为原厂 `dfs_disable=0`（维持 `dfs_offload=1`），且完全不触碰 `wifi0`（`soc0`），仅对独立芯片 `wifi2` 设置 `ignorecac 1`、`usenol 2` 与 `setnoltimeout 1`，兼顾满血 160MHz 秒起与长期运行稳定性。

### 3. 三重持久化与开机自愈架构
1. **无线主脚本内联（`/overlay` 持久化）**：幂等修补 `/lib/wifi/qcawificfg80211.sh`（固化于 `/overlay/upper/lib/wifi/qcawificfg80211.sh`，原版自动备份至 `/data/qcawificfg80211.sh.orig`），每次冷启动 `S20network` 或手动 `wifi reload_legacy wifi2` 均原生生效。
2. **UCI 配置显式声明**：写入 `wireless.wifi2.ignorecac='1'`、`usenol='2'`；即使在路由器网页后台或 App 修改 Wi-Fi 设置冲掉自定义字段，脚本缺省值依然保持生效。
3. **早于网络的开机自愈（`/data` + `S19firewall`）**：自愈脚本驻留于独立 UBIFS 分区 `/data/disable_dfs_cac.sh`，挂载到 `firewall.disable_dfs_cac`（`S19firewall` 早于 `S20network` 运行）与 `/data/auto_start.sh`。即便系统升级重置了 `/overlay`，开机时也会在 Wi-Fi 启动前自动从 `/rom` 重新打好补丁并通过 `sh -n` 语法校验。

---

## 三、安装与使用

> **前置条件**：小米 AX9000 已获取开启永久或临时 Root SSH 权限（原厂固件架构 `ipq807x_64`）。  
> **合规提示**：DFS 机制用于规避气象与航空雷达同频干扰。请确认使用环境远离机场、气象雷达站等敏感区域，并在遵守当地无线电管理法规的前提下仅用于室内技术研究。

### 一键安装

将本仓库文件上传至路由器 `/tmp/ax9000-dfs` 并执行 `install.sh`：

```bash
# 在本地终端执行（请将 192.168.31.1、端口及密钥路径替换为你的路由器实际配置）
ssh -p 22 root@192.168.31.1 "mkdir -p /tmp/ax9000-dfs/scripts"
cat scripts/disable_dfs_cac.sh | ssh -p 22 root@192.168.31.1 "cat > /tmp/ax9000-dfs/scripts/disable_dfs_cac.sh"
cat install.sh | ssh -p 22 root@192.168.31.1 "cat > /tmp/ax9000-dfs/install.sh && sh /tmp/ax9000-dfs/install.sh"
```

> 注：若此前曾手动将 `/sys/module/qca_ol/parameters/dfs_disable` 置为 `1`，安装 V3 后建议执行一次 `reboot` 重启路由器以让 `qca_ol.ko` 按原厂 `dfs_offload=1` 重新加载（切勿使用原厂 `/sbin/wifi load`，小米固件该子命令卸载无线模块后不会自动重新扫描拉起 VAP）。

### 状态核验

SSH 登录路由器后执行以下命令核验：

```bash
# 1. 查看 5G 电竞频段 (wl2) 协商速率与 160MHz 模式
iwconfig wl2
cfg80211tool wl2 get_mode
cfg80211tool wl2 get_chwidth
cfg80211tool wl2 get_cac_state

# 2. 确认 qca_ol dfs_disable 保持原厂 0 且 wifi2 已关闭 NOL / CSA
cat /sys/module/qca_ol/parameters/dfs_disable
radartool -n -i wifi2

# 3. 查看内核 DFS 日志
dmesg | grep -i -E 'dfs|cac|acs' | tail -n 20
```

**预期正常输出示例（已脱敏）：**

```text
wl2       IEEE 802.11axa  ESSID:"Xiaomi_5G_Game"
          Mode:Master  Frequency:5.2 GHz  Access Point: AA:BB:CC:DD:EE:01
          Bit Rate:4.8039 Gb/s   Tx-Power=30 dBm

wl2     get_mode:11AHE160
wl2     get_chwidth:3
wl2     get_cac_state:0

/sys/module/qca_ol/parameters/dfs_disable -> 0

Radar;
Use NOL: no
No Channel Switch announcement
```

---

## 四、一键卸载与恢复原厂

如需恢复原厂默认 DFS CAC 与雷达退避逻辑，执行 `uninstall.sh` 即可无损回滚：

```bash
cat uninstall.sh | ssh -p 22 root@192.168.31.1 "cat > /tmp/uninstall_dfs.sh && sh /tmp/uninstall_dfs.sh"
```

---

## License

[MIT](./LICENSE)
