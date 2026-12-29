# tsubasa_wiki 项目交接文档

**更新时间**：2026-12-29  
**当前脚本版本**：`v1.3.0`  
**对应上游内核**：[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa)（已对照最新 Release `v313.43` 源码深度优化，Wire Protocol 2）

---

## 1. 项目与仓库信息

| 项目 | 值 |
| :--- | :--- |
| **GitHub 仓库** | https://github.com/zepro911/tsubasa_wiki （公开仓库，默认分支 `main`） |
| **脚本直链** | `https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh` |
| **原项目** | https://github.com/AFK-in-RL/tsubasa / https://github.com/AFK-in-RL/yamabiko |

### 仓库文件结构

- [`install.sh`](./install.sh) — 核心一键安装 / 升级 / 调优 / 卸载与运维管理脚本（单文件自包含，纯 `LF` 换行，权限 `100755`）
- [`README.md`](./README.md) — 英文默认主页文档（顶部提供一键切换中文版链接，含 `yamabiko` 与社区客户端 `yamabiko-slugger` 推荐）
- [`README.zh-CN.md`](./README.zh-CN.md) — 中文 Wiki 文档、一键命令汇总与最佳实践说明（顶部提供切换英文版链接）
- [`HANDOFF.md`](./HANDOFF.md) — 本文档（架构决策、变更记录、排错经验与后续规划）
- [`templates/exit.toml.template`](./templates/exit.toml.template) — 服务端最佳配置参考模板
- [`templates/tsubasa-tun.service`](./templates/tsubasa-tun.service) — 官方加固 systemd 服务单元参考
- [`templates/99-tsubasa.conf`](./templates/99-tsubasa.conf) — Linux 内核 UDP 8MB 缓冲与 BBR 优化参考
- [`.gitattributes`](./.gitattributes) / [`.gitignore`](./.gitignore) — 强制 `.sh` 与配置文件使用 `LF` 换行，防止 Windows `autocrlf` 破坏脚本

---

## 2. 已完成提交记录

| Commit | 版本 | 变更内容 |
| :--- | :--- | :--- |
| `dc42374` | `v1.0.0` | 初版交付：一键安装（最佳性能预设）、一键升级（SHA256 校验 + `-check` 预检 + 回滚 + 无感热重载）、一键卸载、多用户 `peers.toml` 管理、交互面板及中文 Wiki。 |
| `dd26ab5` | `v1.0.1` | 根据真实 VPS 部署日志修复两处问题：① 颜色变量改为 Bash ANSI-C 转义 `$'\033[...'`，消除 heredoc 与 `%s` 中的 `\033` 字面量乱码；② 新增 `read_env_password()` 安全读取密码，修复 `source /etc/tsubasa/tun.env` 时因无引号 `TSUBASA_FLAGS=-config /etc/tsubasa/exit.toml` 触发 `Permission denied` 报错。 |
| `b465986` | `v1.1.0` | 新增 **IP 协议模式选择**（`ipv4` / `dual` / `ipv6`，默认改为 `ipv4`）与免重装一键切换命令 `tsubasa ip`；通过 systemd drop-in 进程级屏蔽 IPv6 解决纯 Go 二进制强制优先走 IPv6 的问题。 |
| `4f8a1ed` | `v1.2.0` | ① 修复安装向导与 `tsubasa ip` 中 IP 协议模式（及预设/站点）输入提示仅显示数字编号的问题，改用高亮 `printf` 菜单并在提示行直接标注编号含义与增加非法输入重选；② 新增免重装一键切换部署预设模式命令 `tsubasa mode [quic\|multiport]` 及交互菜单项（自动保留原密码、IP 模式、`peers.toml` 与限速配置，先 `-check` 验证临时配置再原子替换）；③ 修复 `detect_public_ipv6()` 在 `set -e` 下可能返回非零退出码及 `is_interactive()` 的 `/dev/tty` 探测逻辑。 |
| `5631dae` | `v1.3.0` | 对照上游 `v313.43` 源码完成网络极限调优与安全加固：① 全面升级 `/etc/sysctl.d/99-tsubasa.conf`（64MB/内存自适应 TCP/UDP 缓冲、`tcp_slow_start_after_idle=0`、`tcp_fastopen=3`、`netdev_budget`/`somaxconn`、内存自适应 `nf_conntrack` 扩容与短超时回收、`ip_local_port_range=32768 65535` 严格避让 `10000-32767` 逃逸端口池、IPv6 `accept_ra=2` 防 SLAAC 断网）；② 新增现役出口网卡即时调优（`tc qdisc replace ... root fq` 免重启生效 + `ethtool -K` 启用 UDP GSO/GRO 卸载）与 systemd `perf.conf` drop-in（自适应 `Nice=-10` + `ExecStartPre=-/usr/local/bin/tsubasa tune nic`）；③ 专门安全加固：移除高危 `route_localnet=1`（防 CVE-2020-8558）、增加 `tcp_syncookies`/禁 ICMP 重定向与源路由、修复 `save_meta()` 单引号转义防注入、增加参数白名单校验、SHA256 校验改为 Fail-Closed、`exit.toml` 权限收紧为 `640`；④ 新增 SSH 独立入口 `tsubasa tune [auto\|high\|lite\|nic\|status\|reset]`、QUIC 动态多站点 SNI（默认留空 `look-site`）与 `--conn-window` 支持。 |
| `docs` | `v1.3.0` | 将仓库默认主页 `README.md` 切换为英文版并新增 `README.zh-CN.md` 中英文互切入口；在文档与脚本推荐客户端中补充原生多平台社区客户端 [theslugger/yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger)。 |

---

## 3. 核心架构与关键技术决策（维护必读）

以下结论均对照 `AFK-in-RL/tsubasa` 与 `AFK-in-RL/yamabiko` 源码核实，后续迭代请务必保留：

### 3.1 服务端最佳默认配置（`/etc/tsubasa/exit.toml`）
- **`streams = true`**（最关键）：开启端到端 TCP 流模式，配合 `yamabiko` 客户端在高丢包线路下避免 TCP-over-TCP 降速。
- **`transport = "auto"`**：同时监听 UDP 与 Fake-TCP（`tsubasa-tun.service` 已含 `CAP_NET_ADMIN`、`CAP_NET_RAW`、`CAP_NET_BIND_SERVICE`）。
- **`fec = true` + `gateway = true` + `multi = true` + `firewall = true`**：开启自适应 GF(256) 滑动窗口 FEC/HARQ、自动 NAT/Open-Cone NAT/nftables flowtable 加速及防陌生包洪泛。
- **双模式预设**：
  - `quic`（443 空闲时默认）：`:443` + `look = "quic"`，默认留空 `look-site`（适配 `v313.33+` 客户端动态 16 站点 SNI 轮换与 1 秒阻断逃逸），也支持固定回落站点如 `www.fastly.com:443`（注意 `look = "quic"` 不能与 `obfs = true` 同时配置，否则 `cfg.Validate()` 报错）。
  - `multiport`（443 被占用时自动推荐）：`:15300-15307`（最多 64 个端口）+ 自动加密混淆。
- **控制接口与凭证隔离**：`control = "unix:/run/tsubasa-tun.sock"` 用于实时状态查询；连接密码独立存放在 `/etc/tsubasa/tun.env`（`chmod 600`），不写入 `exit.toml`（`chmod 640`），也不暴露在 `ps` 中；`save_meta()` 严格单引号转义防 `source` 注入；SHA256 校验默认 Fail-Closed。
- **Linux 内核与网卡全面调优 + 安全加固（`/etc/sysctl.d/99-tsubasa.conf` + `perf.conf`）**：
  - 安装默认启用 `auto` 档（按总内存自适应缓冲上限：≥1.5GB 用 **64MB** `67108864`，768MB~1.5GB 用 **32MB**，<768MB 用 **16MB**，与 `cmd/tsubasa-tun/memory.go` 预留 1/4 内存给内核缓冲的设计对齐），并可通过 `tsubasa tune high` 强制 64MB 满血档或 `tsubasa tune lite` 切换 8MB 保守档。
  - **关键源码对齐**：`tcp_slow_start_after_idle = 0`（加速 `streams` 复用连接）、`nf_conntrack` 按内存扩容与短超时回收（防 nftables/Open-NAT/flowtable 表满丢包）、`ip_local_port_range = 32768 65535`（严格避开 `relay/freeports.go` 的 `10000-32767` 空闲逃逸端口池）、现役网卡即时 `tc qdisc replace ... root fq` + `ethtool -K` 开启 UDP GSO/GRO（不改 Ring Size 避免网卡闪断），并由 `perf.conf` drop-in 持久化（含容器安全的 `Nice=-10` 降低 `pacer.go` 2ms 令牌桶调度抖动）。
  - **安全红线**：刻意不启用 `net.ipv4.conf.all.route_localnet = 1`（防二层网络访问 `127.0.0.1` / CVE-2020-8558），并在 `tsubasa tune status` 中主动告警；启用 `tcp_syncookies = 1`、`tcp_rfc1337 = 1`、关闭 IPv4/IPv6 ICMP 重定向与源路由；启用 IPv6 转发前先写 `accept_ra = 2` 防 SLAAC 断网；检测 `/etc/sysctl.d/` 晚加载文件的覆盖冲突。

### 3.2 纯 IPv4 模式的底层实现（为什么不能改 `/etc/gai.conf`）
- `AFK-in-RL/tsubasa` 官方发布版使用 `CGO_ENABLED=0` 静态编译，其纯 Go DNS 解析器**不读取 `/etc/gai.conf`**，在双栈 VPS 上硬编码按 RFC 6724 优先使用 IPv6。
- 因此 `ipv4` 模式采用 systemd drop-in 文件 `/etc/systemd/system/tsubasa-tun.service.d/ip-family.conf`：
  ```ini
  [Service]
  RestrictAddressFamilies=~AF_INET6
  ```
- **优势**：① 仅拒绝 `AF_INET6`，完整保留 Fake-TCP GSO 所需的 `AF_PACKET` 以及 `AF_INET`、`AF_UNIX`、`AF_NETLINK`；② 不影响宿主机自身的 IPv6；③ `tsubasa upgrade` 覆盖主 `tsubasa-tun.service` 时 drop-in 不会被覆盖；④ `tsubasa uninstall` 时自动清理整个 `.service.d` 目录。

### 3.3 零中断内核升级机制
1. 通过 `https://github.com/AFK-in-RL/tsubasa/releases/latest` 的 HTTP 重定向解析最新版本（免 GitHub API 限流，失败再回退 API）。
2. 下载 `tsubasa-<ver>-linux-<arch>.tar.gz` 与 `SHA256SUMS-<ver>`，兼容 `*filename` 格式并严格校验 SHA256。
3. 备份旧二进制，先写入 `.new` 再 `mv -f` 原子替换全部 4 个二进制（`tsubasa-tun`、`tsubasa-server`、`tsubasa-client`、`tsubasa-middle`），避免运行中触发 `ETXTBSY`。
4. 执行 `tsubasa-tun -config /etc/tsubasa/exit.toml -check` 预检，**不通过则自动回滚旧二进制**。
5. 对运行中的服务执行 `systemctl reload tsubasa-tun`（发送 `SIGHUP`），触发 Linux 原地 `exec` 无感热重载，不断开现有 TCP 流。

### 3.4 脚本编写注意事项（已踩过的坑）
- 不要在嵌套函数中用 `trap ... RETURN` 清理临时目录（内层会覆盖外层 trap），统一追加到全局 `CLEANUP_PATHS` 数组，由顶层 `EXIT` trap 清理，且 `cleanup_all()` 末尾必须保证返回码为 `0`（避免 `set -e` 影响脚本退出码）。
- 不要对 `/etc/tsubasa/tun.env` 执行 Bash `source`，统一通过 `read_env_password()` 读取。
- 颜色变量必须使用 `$'\033[...'`，禁止使用普通单引号 `'\033[...'`。

---

## 4. 服务器常用运维命令速查

```bash
# 一键安装（交互式 / 静默全自动）
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y

# 已安装后的快捷命令
tsubasa                # 打开交互式运维面板
tsubasa upgrade        # 一键升级最新官方内核（无感热重载）
tsubasa self-update    # 更新 /usr/local/bin/tsubasa 脚本自身
tsubasa mode           # 免重装切换部署预设模式（quic | multiport）
tsubasa ip ipv4        # 免重装切换 IP 协议模式（ipv4 | dual | ipv6）
tsubasa tune           # Linux 网络内核一键调优（auto | high | lite | status | reset）
tsubasa link           # 导出 yamabiko 订阅链接与配置参考
tsubasa status         # 查看版本、部署模式、IP 模式与在线统计
tsubasa peers          # 多用户隔离管理（peers.toml 热重载）
tsubasa logs           # 查看实时 systemd 日志
tsubasa uninstall      # 一键彻底卸载（可选 --keep-config）
```

---

## 5. 客户端调优与中转方案结论

### 5.1 `yamabiko 313.05` 在 Windows + Chrome 看 YouTube 切视频慢的根因与对策
对比 `yamabiko` 与第三方客户端 [TsubasaX](https://github.com/shiyang1026/TsubasaX)（`sing-box` 内核）源码后定位的 4 个原因与标准解决方案：

1. **Chrome 内置安全 DNS (DoH) 绕过 `yamabiko` DNS 拦截器** → 拿到 `googlevideo.com` 的 IPv6 记录后触发 Windows 11 上 `route.ipv6 = "block"` 的 **2~4 秒 IPv6 拒绝超时**。
   - **解决**：关闭 `chrome://settings/security` 中的「使用安全 DNS」。
2. **HTTP/3 (QUIC) 回退等待**（尤其在代理模式或 `http3 = true` 时）。
   - **解决**：在 `chrome://flags/#enable-quic` 中禁用 QUIC，并确保 `yamabiko` 使用**网卡模式**且 `[streams]` 中 `tcp = true`、`http3 = false`。
3. **`yamabiko` 无 FakeIP，未显式配置规则时新 CDN 子域名可能触发自动探测**。
   - **解决**：在 `[route].rules` 中显式加入 `youtube.com`、`googlevideo.com`、`ytimg.com`、`ggpht.com`、`googleapis.com`、`gstatic.com`、`google.com` 为 `proxy`，同时设置 `paths = 4` 与 `[names] serve-stale = "1h"`。
4. **VPS IPv6 出口到 YouTube CDN 绕路/限速**。
   - **解决**：服务端执行 `tsubasa ip ipv4` 切纯 IPv4，客户端保持 `route.ipv6 = "block"`。

### 5.2 前置线路机中转的 3 种架构
1. **独立 VPS 前置（最推荐）**：落地机在 `exit.toml` 增加 `carry-listen` + `carry-password`（独立密码，不可与客户端密码相同）；前置机运行 `tsubasa-middle -listen :443 -next 落地机IP:端口 -transport auto -up-transport auto -fec -obfs -paths 4`；客户端链接改为前置机地址并附加 `&via=链条密码`。**全程端到端加密、前置机零解密、保留 `streams` 且分段抗丢包。**
2. **端口转发面板 / Realm / iptables 前置（最简单）**：直接做 UDP 端口透明转发到落地机，客户端换前置 IP 即可（非 L4 NAT 转发时客户端建议 `transport = "udp"`）。
3. **多机互联**：两台机器均跑 `tsubasa-tun` 并加入同一 `-mesh` 网络，使用 `-out` 指定落地出口。

---

## 6. 后续可扩展方向（Backlog）

- [ ] **集成中转部署到 `install.sh`**：增加 `tsubasa relay`（前置机一键安装 `tsubasa-middle` + systemd）及落地机一键开关 `carry-listen` / 生成带 `via=` 的订阅链接。
- [ ] **GitHub Actions CI**：增加 workflow，每次 push 自动执行 `bash -n`、`shellcheck` 与纯 LF 换行校验。
- [ ] **多线路 `also=` 链接辅助生成**：支持在 `tsubasa link` 时便捷附加备用 IP/端口参数。
- [ ] **客户端 `yamabiko.toml` 模板导出优化**：在 `tsubasa link` 输出的参考配置中自动附带 YouTube/Google 常用 `proxy` 规则与 `serve-stale = "1h"`。
