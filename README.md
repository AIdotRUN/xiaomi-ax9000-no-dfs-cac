# xiaomi-ax9000-no-dfs-cac

针对已开启 SSH / Root 的 **小米路由器 AX9000**（原厂 QSDK / OpenWrt 18.06 固件，IPQ8074 + QCN9024），在不牺牲 **4×4 160MHz（`11AHE160` / 4804 Mbps）** 满血无线速率的前提下，从高通无线驱动与监管域底层彻底解决三大痛点：

1. **去除开机 / 重载 Wi-Fi 时的 DFS CAC 静默等待**（原厂固定阻塞 62s+，实测去除后 ~3.3s ACS 选频结束即刻广播 160MHz 信号，全程零 `CAC_START`）；
2. **去除运行期雷达退避降频与同信道 CSA 重置死循环**（彻底消除 `11AHE160` 掉回 `11AHE80`，并从根源上免疫 `RADAR_DETECT` -> `Beginning CSA` 导致的无线转发停滞与 TCP 长连接断流）；
3. **消除 Intel 无线网卡 LAR 跨国码横跳与 `12 dBm` 功率压制**（保留内核 `regdomain=89` 免 DFS 跑满 160MHz 的同时，关闭 `wifi2` 下所有前端与隐藏 Mesh 回程 VAP 的 `802.11d` Country IE 广播 `countryie=0`）。

---

## 一、背景与深度根因分析

小米 AX9000 的 5G 电竞频段由独立 PCIe 芯片 **QCN9024**（接口名 `wifi2` / `wl2`，硬件滤波覆盖 `5180–5320 MHz`）负责，支持 `4×4 11AHE160`（物理协商速率 **4.8039 Gb/s**）。

在默认 `CN` 国家码（`Regdomain = 87` / `0x57`，`dfsdomain = 4`）下，5G 低频段唯一可用的连续 160MHz 信道块横跨 **36–64 信道**（中心信道 50 / `5250 MHz`），其副 80MHz 段必然覆盖 **52–64（5260–5320 MHz）DFS 雷达信道**：

* **痛点 1：开机 / 重载固定阻塞 62 秒**  
  每次开机或无线重载时，`wl2` 的 ACS 自动选频仅耗时约 **2.5~3.3 秒**，随后立即进入 `dfs CAC_START` 静默监听期，强制等待 **62.1 秒**后才开始广播 SSID：
  ```text
  [   17.004] ieee80211_autoselect_infra_bss_channel: ACS started
  [   19.533] vap-0(wl2): ACS result PCH 40 freq 5200, SCH 44 freq 5220, hw_mode 2 chwidth 160, vht_seg0 50 freq 5250
  [   19.617] ieee80211_dfs_deliver_event: dfs CAC_START event delivered on chan freq 5180..5320.
  [   81.643] dfs_process_cac_completion: cac expired, chan 5200
  ```
* **痛点 2：运行期雷达误报导致降级 `HE80`（默认 `usenol=1/2`）**  
  运行过程中一旦周边环境出现 `5250–5320 MHz` 脉冲干扰触发 `RADAR_DETECT`，驱动会将 52–64 子信道拉入 **NOL（Non-Occupancy List，默认封禁 1800 秒）** 并下发 CSA，将 `11AHE160`（4804 Mbps）永久降级为 `11AHE80`（2402 Mbps）。
* **痛点 3：仅设 `usenol=0` 在高频干扰环境下会引发同信道 CSA 停滞循环**  
  若仅通过 `radartool -n -i wifi2 usenol 0` + `dfstime 0` 禁用 NOL 黑名单，虽然能锁住 `11AHE160` 不降频，但 QCN9024 硬件底层的雷达检测仍在工作：每次环境脉冲触发 `RADAR_DETECT` 时，驱动仍会执行 `dfs_testtimer_task: go back to channel` -> `Beginning CSA to channel <N>` 重置当前 VAP 信道，导致无线数据面每次停滞约 **10 秒**，造成长连接超时断流。
* **痛点 4：非 DFS 监管域广播异国 Country IE 引发 Intel 网卡 LAR 降功率**  
  切换 `wifi2` 至无 DFS 监管域 `89` 后，驱动默认在信标帧中广播 `BH` 国家码（含挂载在 `wifi2` 上的隐藏 Mesh 回程 VAP）；当周围同时存在广播 `CN` 国家码的射频（如本机 `wl0` 或邻近 AP）时，Intel `AX200`/`AX210` 等网卡的 **LAR（Location Aware Regulatory）** 机制会在 `CN` 与 `BH` 之间反复横跳并将客户端发射功率压制到 `12 dBm`。

---

## 二、技术方案与实测演进记录（V6 终极完全体）

### 1. 仅针对 `wifi2`（QCN9024）的监管域根源免疫 + 静默 `802.11d` + 纵深兜底
V6 方案**不改低频宽、不触碰其它射频（`wifi0` / `wifi1` 保持原厂 `CN` 广播）、不修改内核全局模块参数**，仅在 `phy = wifi2`（QCN9024 独立 160MHz 射频）初始化时精准介入：

| 层级 | 指令 / 参数 | 作用说明 |
| :--- | :--- | :--- |
| **监管域根源去 DFS** | `cfg80211tool wifi2 setRegdomain 89` | 将 `wifi2` 单独切换至高通 `reg_db` 中的 `APL` 无 DFS 监管域 **`89`（`0x59`）**：**36–64 全部 8 个信道完整开放 `VHT160` / `11AHE160`（`4.8039 Gb/s`）**，且 **`get_dfsdomain` 直接变为 `0`（非 DFS 域）**。开机/重载零 `CAC_START`，运行期彻底免疫雷达脉冲（`bangradar` 强制注入下 `dmesg` 零 `RADAR_DETECT`、零 `Beginning CSA`，连续 Ping **丢包率 0.0%**） |
| **关闭 `802.11d` 国家码广播** | `cfg80211tool <vap> countryie 0` | 针对 `wifi2` 下所有 VAP（含主 AP `wl2` 与小米 Mesh 隐藏回程 VAP）默认强制 `countryie=0`，保留内核 `regdomain=89` 免 DFS 能力的同时不再向空口广播 `BH` 国家码，彻底消除 Intel 网卡 LAR 横跳与 `12 dBm` 功率限制 |
| **开机 CAC 与防降频兜底** | `radartool -n -i wifi2 ignorecac 1` + `usenol 0` + `dfstime 0` + `setnoltimeout 1` | 双重保险：即使后续手动调整过监管域参数，依然跳过 62s `CAC_START` 并禁止回落至 `11AHE80` |

### 2. 关键踩坑警示（切勿修改 `qca_ol` 全局 `dfs_disable` 或操作 `wifi0`）
在 AX9000 混合 SoC 架构（`soc0` 为 IPQ8074 内置 AHB Q6 射频 `wifi0`/`wifi1`，`soc1` 为 PCIe 挂载的 QCN9024 `wifi2`）实测证实：
* 若向 `qca_ol.ko` 传入全局模块参数 `dfs_disable=1`（导致 `dfs_offload=0`）或对内置射频 `wifi0`（`soc0`）操作 `radartool disable`，IPQ8074 内置 Q6 WCSS 固件会在运行约 **22 分 44 秒（1363 秒）** 后固定触发 `[soc0]: XXX TARGET ASSERTED XXX`（`ol_ath_wifi_ssr`）并导致整机 Kernel Panic 重启。
* **V6 方案**强制保持 `qca_ol` 模块参数为原厂 `dfs_disable=0`（维持 `dfs_offload=1`），且完全不触碰 `wifi0` / `wifi1`（`soc0`），同时实现 **满血 160MHz 秒起**、**彻底免疫运行期雷达 CSA 停滞**、**兼容 Intel LAR 满功率发射** 与 **整机长期稳定运行**。

### 3. 三重持久化与开机自愈架构
1. **无线主脚本内联（`/overlay` 持久化）**：幂等修补 `/lib/wifi/qcawificfg80211.sh`（始终基于纯净 `/rom/lib/wifi/qcawificfg80211.sh` 生成并自动升级旧版补丁，原版备份于 `/data/qcawificfg80211.sh.orig`），为 `wifi2` 及旗下所有 VAP 提供默认 `regdomain=89`、`countryie=0`、`ignorecac=1`、`usenol=0`；即使在米家 App 或网页后台修改 Wi-Fi 设置冲掉自定义 UCI 字段，脚本默认参数依然生效。
2. **UCI 配置显式声明**：写入 `wireless.wifi2.regdomain='89'`、`ignorecac='1'`、`usenol='0'` 以及 `wifi2` 关联 `wifi-iface` 的 `countryie='0'`。
3. **早于网络的开机自愈（`/data` + `S19firewall`）**：自愈脚本驻留于独立 UBIFS 分区 `/data/disable_dfs_cac.sh`，挂载至 `firewall.disable_dfs_cac`（`S19firewall` 早于 `S20network` 运行）与 `/data/auto_start.sh`。即便系统升级重置了 `/overlay`，开机时也会在 Wi-Fi 启动前自动从 `/rom` 重新打好补丁并通过 `sh -n` 语法校验。

---

## 三、安装与使用

> **前置条件**：小米 AX9000 已开启 Root SSH 权限（原厂固件架构 `ipq807x_64`）。  
> **合规提示**：DFS 机制用于规避气象与航空雷达同频干扰。请确认使用环境远离机场、气象雷达站等敏感区域，并在遵守当地无线电管理法规的前提下仅用于室内技术研究。

### 一键安装（或从旧版平滑升级至 V6）

将本仓库文件上传至路由器 `/tmp/ax9000-dfs` 并执行 `install.sh`：

```bash
# 在本地终端执行（请将 192.168.31.1、端口及密钥路径替换为你的路由器实际配置）
ssh -p 22 root@192.168.31.1 "mkdir -p /tmp/ax9000-dfs/scripts"
cat scripts/disable_dfs_cac.sh | ssh -p 22 root@192.168.31.1 "cat > /tmp/ax9000-dfs/scripts/disable_dfs_cac.sh"
cat install.sh | ssh -p 22 root@192.168.31.1 "cat > /tmp/ax9000-dfs/install.sh && sh /tmp/ax9000-dfs/install.sh"
```

### 状态核验

SSH 登录路由器后执行以下命令核验：

```bash
# 1. 查看 5G 电竞频段 (wl2) 协商速率、160MHz 模式、无 DFS 域及 countryie=0 状态
iwconfig wl2
cfg80211tool wl2 get_mode
cfg80211tool wl2 get_chwidth
cfg80211tool wifi2 getRegdomain
cfg80211tool wl2 get_dfsdomain
cfg80211tool wl2 get_countryie

# 2. 确认 qca_ol dfs_disable 保持原厂 0
cat /sys/module/qca_ol/parameters/dfs_disable

# 3. 压测验证：强制模拟雷达脉冲注入，确认 dmesg 零 RADAR_DETECT 且零 Beginning CSA
radartool -n -i wifi2 bangradar
dmesg | grep -i -E 'RADAR_DETECT|Beginning CSA' | tail -n 5
```

**预期正常输出示例（已脱敏）：**

```text
wl2       IEEE 802.11axa  ESSID:"Xiaomi_5G_Game"
          Mode:Master  Frequency:5.24 GHz  Access Point: AA:BB:CC:DD:EE:01
          Bit Rate:4.8039 Gb/s   Tx-Power=23 dBm

wl2     get_mode:11AHE160
wl2     get_chwidth:3
wifi2   getRegdomain:89
wl2     get_dfsdomain:0
wl2     get_countryie:0

/sys/module/qca_ol/parameters/dfs_disable -> 0
```

---

## 四、一键卸载与恢复原厂

如需恢复原厂默认 `CN` 监管域、`802.11d` 国家码广播、DFS CAC 与雷达退避逻辑，执行 `uninstall.sh` 即可无损回滚：

```bash
cat uninstall.sh | ssh -p 22 root@192.168.31.1 "cat > /tmp/uninstall_dfs.sh && sh /tmp/uninstall_dfs.sh"
```

---

## License

[MIT](./LICENSE)
