# tsubasa_wiki — tsubasa 一键安装、升级、调优、卸载与最佳实践脚本

<p>
  <a href="./README.md">English</a> | <strong>简体中文</strong>
</p>

面向 **[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa)** 的 Linux 服务端一键部署与运维脚本。  
安装时自动按官方最新特性将 `tsubasa-tun` 调优至**最佳可用且安全加固的状态**，并支持**一键安装、一键无感升级最新内核、独立网络内核一键调优（`tsubasa tune`）、一键彻底卸载**以及多用户热重载管理。

> **关于原项目**：`tsubasa` 是一款专为高丢包、乱序、特定包长丢弃或 UDP 受限线路打造的抗丢包隧道与 VPN（采用自适应 GF(256) 滑动窗口 FEC + HARQ、多路径优选、TCP 流模式、X25519 + Argon2id + ML-KEM-768 后量子混合加密、Chrome HTTP/3 QUIC 伪装及 UDP/Fake-TCP 自动切换）。  
> 原项目遵循 [PolyForm Noncommercial License 1.0.0](https://github.com/AFK-in-RL/tsubasa/blob/main/LICENSE)（非商业用途免费）。

---

## 一键命令

### 1. 一键安装（交互式向导，默认配置到最佳状态）

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install
```

全自动无人值守一键安装（全部采用最佳默认参数）：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y
```

### 2. 一键升级到最新内核（严格校验 + 无感热重载不断线）

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) upgrade
```

已安装后直接输入快捷命令即可：

```bash
tsubasa upgrade
```

### 3. 一键彻底卸载

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) uninstall
```

或免确认直接彻底清理：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) uninstall -y
```

### 4. 一键网络内核调优与安全加固（可独立运行，无需重装）

```bash
# 交互式查看当前内核网络参数并一键调优（无需安装 tsubasa 也可直接运行）
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) tune

# 已安装后直接使用快捷命令
tsubasa tune              # 交互式菜单（智能自适应 / 满血 64MB / 轻量 8MB / 网卡加速 / 体检 / 恢复默认）
tsubasa tune auto         # 智能按内存自适配（≥1.5GB 自动 64MB 满血 + 网卡 GSO/GRO + conntrack + 安全加固）
tsubasa tune high         # 强制 64MB 满血高性能调优（高带宽/高延迟专线推荐）
tsubasa tune lite         # 轻量 8MB 保守调优（极低内存小鸡/容器）
tsubasa tune nic          # 仅刷新现役出口网卡 fq 队列与 UDP GSO/GRO 卸载
tsubasa tune status       # 查看内核参数、现役网卡加速、丢包统计与安全提示
```

### 5. 打开交互式运维面板

安装完成后，在终端随时输入以下命令即可呼出完整管理面板（状态查看、导出订阅链接、模式/IP 切换、网络内核一键调优、多用户管理、热重载、实时日志等）：

```bash
tsubasa
```

---

## 为什么安装后即“最好用的状态”？

本脚本严格对照 `AFK-in-RL/tsubasa` 官方最新内核（`v313.43`）源码与实测文档，在安装时自动完成以下关键配置与系统调优：

| 优化项 | 自动配置内容 | 带来的效果 |
| :--- | :--- | :--- |
| **TCP 流模式 (`streams = true`)** | 默认强制开启 | **最核心提速开关**。搭配 **[yamabiko](https://github.com/AFK-in-RL/yamabiko)** 或 **[yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger)** 时，TCP 走端到端可靠流而非隧道内二次重传，在 5%~20% 丢包线路下可稳定跑出 **85%+ 带宽**（`v313.43+` 双端还支持 0-RTT DNS 投机建连）。 |
| **双传输自适应 (`transport = "auto"`)** | 同时监听 UDP 与 Fake-TCP | 日常走低开销 UDP；遇到运营商 QOS 限速或阻断 UDP 时，客户端自动无缝切换至 Fake-TCP，无需改服务端配置。 |
| **智能伪装 / 多端口预设 (`tsubasa mode`)** | 自动检测 443 端口占用，装后免重装随时切换 | **模式 1（默认）**：`:443` + `look = "quic"`，默认采用 `v313.33+` **动态多站点 SNI**（留空 `look-site`，自动适配客户端多路径 16 个 HTTP/3 站点与 1 秒阻断逃逸），也支持固定回落站点。<br>**模式 2**：`:15300-15307` 多端口跳跃 + 加密混淆，避免单端口限速/封锁，并发挥多路由 ECMP 优势。<br>已安装后随时运行 `tsubasa mode` 即可免重装切换，自动保留原密码、IP 模式与多用户配置。 |
| **自适应 FEC 纠错 (`fec = true`)** | 默认开启 | 启用 GF(256) 滑动窗口前向纠错 + HARQ 补发；无丢包线路几乎零开销，高丢包线路原地重建丢失数据包。 |
| **多设备网关 (`gateway` + `multi`)** | 默认开启 | 自动配置转发、Open-Cone NAT（对游戏/P2P 友好）与 nftables flowtable 内核快速路径；退出服务时自动还原网络状态。 |
| **防火墙自愈与防洪泛 (`firewall = true`)** | 自动安装 `nftables` 并启用 | 自动穿透本机 ufw / firewalld / nftables 放行规则，并在内核层对陌生包限速防 DDoS。 |
| **Linux 内核与网卡全面调优 + 安全加固 (`tsubasa tune`)** | 写入 `/etc/sysctl.d/99-tsubasa.conf` + 现役网卡即时生效 + systemd `Nice=-10` | ① **吞吐与低延迟**：自动开启 **fq + BBR**（含现役网卡即时 `tc qdisc replace` 免重启生效）、**64MB/内存自适应** TCP/UDP 缓冲、`tcp_slow_start_after_idle=0`、`tcp_fastopen=3`、网卡 UDP GSO/GRO（`tx-udp-segmentation` / `rx-udp-gro-forwarding`）卸载、`nf_conntrack` 扩容与短超时回收，且 `ip_local_port_range=32768 65535` 严格避开 `tsubasa` 空闲逃逸端口段 (`10000-32767`)。<br>② **安全与防踩坑**：启用 `tcp_syncookies`、`tcp_rfc1337`、禁用 ICMP 重定向与源路由、**拒绝开启高危 `route_localnet=1`**（防 CVE-2020-8558）；IPv6 转发前自动配 `accept_ra=2` 防 SLAAC 断网；SHA256 校验默认严格失败中止（Fail-Closed）。 |
| **安全凭证隔离** | 强随机密码存于 `/etc/tsubasa/tun.env` (`600`) | 密码不出现在 `ps` 进程列表中，也不明文写在 `exit.toml` (`640`) 中，分享配置更安全。 |
| **零中断内核升级** | 原子替换 + `-check` 预检 + `SIGHUP` 热重载 | 升级前自动校验 SHA256 与配置兼容性（失败自动回滚）；通过 `systemctl reload tsubasa-tun` 平滑交接内核，**不断开客户端现有 TCP 连接**。 |
| **IP 协议自由切换 (`--ip-mode` / `tsubasa ip`)** | 安装可选、装后免重装随时切换 | 支持 **仅 IPv4（默认推荐）**、**IPv4+IPv6 双栈**、**IPv6 优先接入** 三种模式。纯 IPv4 模式通过 systemd 进程级 `RestrictAddressFamilies=~AF_INET6` 强制 `tsubasa-tun`（含 `streams` 纯 Go 解析器）全部走 IPv4，彻底避免双栈 VPS 优先走 IPv6 导致的送中或流媒体/AI 风控，且**不影响宿主机自身 IPv6**。 |
| **一键导出客户端链接** | 调用官方 `tsubasa-tun -link` | 安装结束立即输出可直接粘贴进客户端面板的 `tsubasa://...` 链接及 `yamabiko.toml` 片段。 |

---

## 高级命令行参数

支持通过参数进行全自动化定制（适合批量部署与 CI/CD）：

```bash
# 仅安装/使用纯 IPv4（推荐，避免 IPv6 送中或风控）
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y --ip-mode ipv4

# 安装时强制启用 64MB 满血网络内核调优（默认 auto 按内存自适应，也可选 lite / skip）
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y --tune high

# 独立一键网络内核调优（无需安装 tsubasa 也可直接用于中转机或普通 VPS）
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) tune high

# 已安装后免重装一键切换部署模式（QUIC 伪装 ↔ 多端口跳跃，自动保留密码/IP模式/多用户）
tsubasa mode
tsubasa mode multiport
tsubasa mode quic --port 443 --sni auto

# 已安装后免重装一键切换 IP 协议（ipv4 / dual / ipv6）
tsubasa ip ipv4
tsubasa ip dual
tsubasa ip ipv6

# 使用自定义域名、指定端口段、端口限速保护与高 BDP 窗口，静默安装
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y \
  --mode multiport \
  --port 15300-15307 \
  --host vpn.example.com \
  --max-rate 450M \
  --conn-window 128M

# 使用 QUIC 伪装模式并自定义固定回落站点
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y \
  --mode quic \
  --port 443 \
  --sni www.fastly.com:443 \
  --host vps.example.com

# 网络访问 GitHub 较慢时，可指定加速镜像前缀（安装与后续升级均会自动复用）
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install \
  --mirror https://gh-proxy.com/

# 卸载但保留 /etc/tsubasa 配置文件
tsubasa uninstall -y --keep-config
```

查看全部可用参数：

```bash
tsubasa --help
```

---

## 推荐客户端与连接指南

以下两款客户端均完整兼容 `tsubasa` Wire Protocol v2、`tsubasa://` 订阅链接与高速 `streams` 模式，按设备按需选用即可：

| 客户端 | 支持平台 | 特点说明 |
| :--- | :--- | :--- |
| **[AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko/releases)**（官方推荐） | Windows · macOS · Linux | 原作者维护的官方桌面客户端，第一时间同步最新协议特性（如 `v313.43` 0-RTT DNS 投机建连、16 站点动态 SNI 轮换、智能分流与网卡/代理模式）。 |
| **[theslugger/yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger)**（官方之外更新及时、好用的社区版） | **macOS · iOS (<15 MiB) · Android · Windows** | 更新非常及时的独立原生多平台客户端（Apple 端 Swift + C SIMD、Android 端纯 Kotlin/JVM、Windows 端 Rust + GPUI，无 Electron / 无 Go 运行时负担），紧跟上游 Wire Protocol v2 与 `v313.33+` 特性，**尤其适合 iOS / Android 移动端以及追求轻量原生体验的用户**。 |

### 快速连接步骤

1. 下载并安装上方任一客户端（**[yamabiko](https://github.com/AFK-in-RL/yamabiko/releases)** 或 **[yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger/releases)**）。
2. 在服务端运行 `tsubasa link` 获取 `tsubasa://...` 订阅链接。
3. 打开客户端面板直接粘贴导入即可连接。
4. 在日志中确认已启用高速流模式（`yamabiko` 中显示 **`the exit takes streams`**）。

> **云厂商安全组提醒**：
> - **最小暴露面（推荐默认）**：在云厂商（AWS、GCP、Oracle、阿里云、腾讯云等）控制台放行所选端口即可（默认 **UDP 443 + TCP 443**，或多端口模式下的 **UDP/TCP 15300-15307**）。
> - **进阶抗阻断（可选）**：如确认本机 `10000-32767` 端口段没有其他需隐藏的公网 UDP 服务，可额外放行 **UDP 10000-32767**，以激活 `v313.33+` 的空闲端口 1 秒阻断逃逸与自动多端口扩容。

---

## 仓库目录结构

```text
tsubasa_wiki/
├── install.sh                    # 核心一键安装 / 升级 / 调优 / 卸载与运维管理脚本（单文件自包含）
├── README.md                     # 英文主页文档（默认展示）
├── README.zh-CN.md               # 中文 Wiki 使用文档与最佳实践说明
├── HANDOFF.md                    # 项目架构决策、版本记录与交接文档
└── templates/
    ├── exit.toml.template        # 服务端最佳配置参考模板
    ├── tsubasa-tun.service       # 官方加固 systemd 单元参考
    └── 99-tsubasa.conf           # Linux 内核网络全面调优与安全加固模板
```

## 系统要求

- **操作系统**：Linux（支持 `systemd`，推荐 Debian 11/12/13、Ubuntu 20.04/22.04/24.04、Rocky/Alma/RHEL 8/9+）
- **CPU 架构**：`amd64` (`x86_64`) 或 `arm64` (`aarch64`)（拥有 AVX-512 + GFNI + VAES 指令集的 CPU 性能最佳，可用 `tsubasa status` 查看 `fec gfni512` 状态）
- **内核条件**：具备 `/dev/net/tun` 设备与 `root` 权限（OpenVZ / LXC 容器需先在面板开启 TUN/TAP）

## 致谢与许可

- 原项目：[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) 与 [AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko)
- 社区原生客户端：[theslugger/yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger)（独立非官方实现，遵循 PolyForm Noncommercial 1.0.0 许可）
- 本仓库中的一键安装脚本与文档仅供学习与个人部署便利；`tsubasa` 本身受其原仓库 `PolyForm-Noncommercial-1.0.0` 许可证约束。
