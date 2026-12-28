# tsubasa_wiki — tsubasa 一键安装、升级、卸载与最佳实践脚本

面向 **[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa)** 的 Linux 服务端一键部署与运维脚本。  
安装时自动按官方最新特性将 `tsubasa-tun` 调优至**最佳可用状态**，并支持**一键安装、一键无感升级最新内核、一键彻底卸载**以及多用户热重载管理。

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

### 4. 打开交互式运维面板

安装完成后，在终端随时输入以下命令即可呼出完整管理面板（状态查看、导出订阅链接、多用户管理、热重载、实时日志等）：

```bash
tsubasa
```

---

## 为什么安装后即“最好用的状态”？

本脚本严格对照 `AFK-in-RL/tsubasa` 官方最新内核架构与实测文档，在安装时自动完成以下关键配置与系统调优：

| 优化项 | 自动配置内容 | 带来的效果 |
| :--- | :--- | :--- |
| **TCP 流模式 (`streams = true`)** | 默认强制开启 | **最核心提速开关**。搭配官方客户端 **[yamabiko](https://github.com/AFK-in-RL/yamabiko)** 时，TCP 走端到端可靠流而非隧道内二次重传，在 5%~20% 丢包线路下可稳定跑出 **85%+ 带宽**（不开启则可能仅剩 10~50%）。 |
| **双传输自适应 (`transport = "auto"`)** | 同时监听 UDP 与 Fake-TCP | 日常走低开销 UDP；遇到运营商 QOS 限速或阻断 UDP 时，客户端自动无缝切换至 Fake-TCP，无需改服务端配置。 |
| **智能伪装 / 多端口预设 (`tsubasa mode`)** | 自动检测 443 端口占用，装后免重装随时切换 | **模式 1（默认）**：`:443` + `look = "quic"` + `look-site = "www.fastly.com:443"`，完美模拟 Chrome HTTP/3 & HTTPS 握手，主动探测者会被透明转发到真实支持 HTTP/3 + 0-RTT 的目标站点。<br>**模式 2**：`:15300-15307` 多端口跳跃 + 加密混淆，避免单端口限速/封锁，并发挥多路由 ECMP 优势。<br>已安装后随时运行 `tsubasa mode` 即可免重装切换，自动保留原密码、IP 模式与多用户配置。 |
| **自适应 FEC 纠错 (`fec = true`)** | 默认开启 | 启用 GF(256) 滑动窗口前向纠错 + HARQ 补发；无丢包线路几乎零开销，高丢包线路原地重建丢失数据包。 |
| **多设备网关 (`gateway` + `multi`)** | 默认开启 | 自动配置转发、Open-Cone NAT（对游戏/P2P 友好）与 nftables flowtable 内核快速路径；退出服务时自动还原网络状态。 |
| **防火墙自愈与防洪泛 (`firewall = true`)** | 自动安装 `nftables` 并启用 | 自动穿透本机 ufw / firewalld / nftables 放行规则，并在内核层对陌生包限速防 DDoS。 |
| **Linux 内核网络调优** | 写入 `/etc/sysctl.d/99-tsubasa.conf` | 将 `net.core.rmem_max` / `wmem_max` 提升至 **8MB**（避免 Linux 默认 208KB 缓冲在大带宽突发下丢包），并自动开启 **fq + BBR** 加速出站 TCP。 |
| **安全凭证隔离** | 强随机密码存于 `/etc/tsubasa/tun.env` (`600`) | 密码不出现在 `ps` 进程列表中，也不明文写在 `exit.toml` 中，分享配置更安全。 |
| **零中断内核升级** | 原子替换 + `-check` 预检 + `SIGHUP` 热重载 | 升级前自动校验 SHA256 与配置兼容性（失败自动回滚）；通过 `systemctl reload tsubasa-tun` 平滑交接内核，**不断开客户端现有 TCP 连接**。 |
| **IP 协议自由切换 (`--ip-mode` / `tsubasa ip`)** | 安装可选、装后免重装随时切换 | 支持 **仅 IPv4（默认推荐）**、**IPv4+IPv6 双栈**、**IPv6 优先接入** 三种模式。纯 IPv4 模式通过 systemd 进程级 `RestrictAddressFamilies=~AF_INET6` 强制 `tsubasa-tun`（含 `streams` 纯 Go 解析器）全部走 IPv4，彻底避免双栈 VPS 优先走 IPv6 导致的送中或流媒体/AI 风控，且**不影响宿主机自身 IPv6**。 |
| **一键导出客户端链接** | 调用官方 `tsubasa-tun -link` | 安装结束立即输出可直接粘贴进 `yamabiko` 面板的 `tsubasa://...` 链接及 `yamabiko.toml` 片段。 |

---

## 高级命令行参数

支持通过参数进行全自动化定制（适合批量部署与 CI/CD）：

```bash
# 仅安装/使用纯 IPv4（推荐，避免 IPv6 送中或风控）
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y --ip-mode ipv4

# 已安装后免重装一键切换部署模式（QUIC 伪装 ↔ 多端口跳跃，自动保留密码/IP模式/多用户）
tsubasa mode
tsubasa mode multiport
tsubasa mode quic --port 443 --sni www.fastly.com:443

# 已安装后免重装一键切换 IP 协议（ipv4 / dual / ipv6）
tsubasa ip ipv4
tsubasa ip dual
tsubasa ip ipv6

# 使用自定义域名、指定端口段与端口限速保护，静默安装
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y \
  --mode multiport \
  --port 15300-15307 \
  --host vpn.example.com \
  --max-rate 500M

# 使用 QUIC 伪装模式并自定义回落站点
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y \
  --mode quic \
  --port 443 \
  --sni developer.mozilla.org:443 \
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

## 客户端连接指南（强烈推荐 yamabiko）

1. 前往官方客户端仓库下载 **[yamabiko](https://github.com/AFK-in-RL/yamabiko/releases)**（支持 Windows / macOS / Linux，带桌面面板、智能分流与高速流模式）。
2. 在服务端运行 `tsubasa link` 获取 `tsubasa://...` 链接。
3. 打开 `yamabiko` 桌面面板直接粘贴导入即可连接。
4. 在 `yamabiko` 日志中确认看到 **`the exit takes streams`**，即表示已成功开启高速 TCP 流模式。

> **云厂商安全组提醒**：虽然 `tsubasa` 会自动管理 Linux 本机防火墙，但您仍需在云厂商（AWS、GCP、Oracle、阿里云、腾讯云等）控制台的**安全组 / 防火墙**中放行所选端口（默认 **UDP 443 + TCP 443**，或多端口模式下的 **UDP/TCP 15300-15307**）。

---

## 仓库目录结构

```text
tsubasa_wiki/
├── install.sh                    # 核心一键安装 / 升级 / 卸载与运维管理脚本（单文件自包含）
├── README.md                     # 中文 Wiki 使用文档与最佳实践说明
└── templates/
    ├── exit.toml.template        # 服务端最佳配置参考模板
    ├── tsubasa-tun.service       # 官方加固 systemd 单元参考
    └── 99-tsubasa.conf           # Linux 内核 UDP 缓冲与 BBR 优化参考
```

## 系统要求

- **操作系统**：Linux（支持 `systemd`，推荐 Debian 11/12/13、Ubuntu 20.04/22.04/24.04、Rocky/Alma/RHEL 8/9+）
- **CPU 架构**：`amd64` (`x86_64`) 或 `arm64` (`aarch64`)（拥有 AVX-512 + GFNI + VAES 指令集的 CPU 性能最佳，可用 `tsubasa status` 查看 `fec gfni512` 状态）
- **内核条件**：具备 `/dev/net/tun` 设备与 `root` 权限（OpenVZ / LXC 容器需先在面板开启 TUN/TAP）

## 致谢与许可

- 原项目：[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) 与 [AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko)
- 本仓库中的一键安装脚本与中文文档仅供学习与个人部署便利；`tsubasa` 本身受其原仓库 `PolyForm-Noncommercial-1.0.0` 许可证约束。
