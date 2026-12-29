# tsubasa_wiki — One-Click Installer, Zero-Downtime Upgrader, Kernel Tuner & Best-Practice Script for tsubasa

<p>
  <strong>English</strong> | <a href="./README.zh-CN.md">简体中文</a>
</p>

A self-contained Linux server deployment, kernel/NIC optimization, and operations toolkit for **[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa)**.  
Out of the box, it configures `tsubasa-tun` to its **best-performing, hardened production state** and provides **one-click install, zero-downtime kernel upgrade, standalone network/security tuning (`tsubasa tune`), multi-user hot reload, and clean uninstall**.

> **About upstream `tsubasa`**: `tsubasa` is a high-loss-resistant tunnel & full-IP VPN built for lossy, reordered, packet-size-filtered, or UDP-throttled networks (adaptive GF(256) sliding-window FEC + HARQ, multi-path selection, end-to-end TCP `streams` mode, X25519 + Argon2id + ML-KEM-768 post-quantum hybrid crypto, Chrome HTTP/3 QUIC disguise, and UDP/Fake-TCP auto failover).  
> Upstream is licensed under the [PolyForm Noncommercial License 1.0.0](https://github.com/AFK-in-RL/tsubasa/blob/main/LICENSE) (free for noncommercial use).

---

## Quick Start (One-Click Commands)

### 1. One-Click Install (Interactive Wizard, Best-Practice Defaults)

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install
```

Fully unattended installation using optimal defaults:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y
```

### 2. Zero-Downtime Upgrade to Latest Release (SHA256 Verified + `SIGHUP` Hot Reload)

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) upgrade
```

Once installed, simply run the shortcut command:

```bash
tsubasa upgrade
```

### 3. Clean Uninstall

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) uninstall
```

Or non-interactive uninstall:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) uninstall -y
```

### 4. Standalone Linux Network & Security Tuning (No Reinstall Required)

```bash
# Run directly on any Linux VPS (works even without installing tsubasa)
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) tune

# Shortcut commands after installation
tsubasa tune              # Interactive wizard (auto / high 64MB / lite 8MB / nic / status / reset)
tsubasa tune auto         # Memory-adaptive tuning (>=1.5GB -> 64MB buffers + NIC GSO/GRO + conntrack + hardening)
tsubasa tune high         # Force full 64MB TCP/UDP buffers (recommended for high-BDP / high-bandwidth links)
tsubasa tune lite         # Conservative 8MB profile (for low-RAM containers / small VPSes)
tsubasa tune nic          # Refresh active WAN NIC fq qdisc & UDP GSO/GRO offloads only
tsubasa tune status       # Inspect live kernel sysctls, NIC offload, rx_dropped & security warnings
```

### 5. Interactive Operations Panel

After installation, run `tsubasa` anytime in SSH to open the management menu (status & health check, subscription link export, preset/IP mode switching, one-click network tuning, multi-user `peers.toml` management, hot reload, live logs, etc.):

```bash
tsubasa
```

---

## Why Is It Ready for Peak Performance Out of the Box?

Every default is verified directly against the latest `AFK-in-RL/tsubasa` (`v313.43`) source code:

| Feature | Automated Configuration | Real-World Impact |
| :--- | :--- | :--- |
| **TCP Streams Mode (`streams = true`)** | Enabled by default | **Biggest throughput multiplier.** With compatible clients such as **[yamabiko](https://github.com/AFK-in-RL/yamabiko)** or **[yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger)**, TCP runs as end-to-end reliable streams instead of TCP-over-TCP, sustaining **85%+ line rate even under 5%–20% packet loss** (plus 0-RTT speculative DNS on `v313.43+`). |
| **Dual Transport (`transport = "auto"`)** | Listens on UDP + Fake-TCP | Uses low-overhead UDP normally; seamlessly switches to Fake-TCP whenever ISPs throttle or block UDP, with zero server reconfiguration. |
| **Smart Disguise / Multi-Port Presets (`tsubasa mode`)** | Auto-detects port `443`; hot-switchable anytime | **Preset 1 (Default — `quic`)**: `:443` + `look = "quic"` with `v313.33+` **dynamic multi-SNI** (empty `look-site`, automatically following clients' 16 vetted HTTP/3 sites and ~1s port-escape failover), or a fixed fallback site.<br>**Preset 2 (`multiport`)**: `:15300-15307` port range + encrypted obfuscation to bypass per-port throttling and leverage ECMP.<br>Run `tsubasa mode` anytime to switch without reinstalling (preserves passwords, IP mode & `peers.toml`). |
| **Adaptive FEC + HARQ (`fec = true`)** | Enabled by default | GF(256) sliding-window FEC + HARQ: near-zero overhead on clean links, in-place packet reconstruction on lossy routes. |
| **Multi-Client Gateway (`gateway` + `multi`)** | Enabled by default | Auto-configures forwarding, Open-Cone NAT (gaming/P2P friendly), and `nftables` flowtable fast-path; cleanly reverted on service stop. |
| **Firewall & Flood Shield (`firewall = true`)** | Installs `nftables` & enables kernel rate-limiting | Auto-punches host `ufw`/`firewalld`/`nftables` rules and rate-limits stranger floods in-kernel before packets hit userspace. |
| **Kernel & NIC Tuning + Security Hardening (`tsubasa tune`)** | `/etc/sysctl.d/99-tsubasa.conf` + live NIC `fq`/GSO/GRO + systemd `Nice=-10` | **Speed & stability**: enables **fq + BBR** (including immediate `tc qdisc replace` on the active WAN NIC without reboot), **64MB / memory-adaptive** TCP & UDP buffers, `tcp_slow_start_after_idle=0`, `tcp_fastopen=3`, NIC UDP GSO/GRO (`tx-udp-segmentation` / `rx-udp-gro-forwarding`), memory-adaptive `nf_conntrack` scaling & short timeouts, and `ip_local_port_range=32768 65535` (strictly clear of `tsubasa`'s `10000–32767` free escape ports).<br>**Security**: enables `tcp_syncookies`, `tcp_rfc1337`, disables ICMP redirects & source routing, **never enables `route_localnet=1`** (prevents CVE-2020-8558), sets IPv6 `accept_ra=2` before forwarding to avoid SLAAC route loss, and enforces fail-closed SHA256 verification. |
| **Credential Isolation** | Strong random PSK in `/etc/tsubasa/tun.env` (`600`) | Password never appears in `ps` or `exit.toml` (`640`), keeping configs safe to share. |
| **Zero-Downtime Upgrade** | Atomic binary swap + `-check` + `SIGHUP` reload | Verifies SHA256 (fail-closed) and validates config with `-check` (auto-rollback on failure); reloads via `systemctl reload tsubasa-tun` **without dropping open TCP streams**. |
| **Flexible IP Protocol Mode (`--ip-mode` / `tsubasa ip`)** | Selectable at install & switchable anytime | Supports **IPv4-only (default recommended)**, **Dual-stack (`dual`)**, and **IPv6-first (`ipv6`)**. IPv4-only uses systemd `RestrictAddressFamilies=~AF_INET6` to force `tsubasa-tun` (including Go's pure-Go resolver) strictly onto IPv4 **without affecting the host's own IPv6**. |
| **Instant Client Links** | Wraps official `tsubasa-tun -link` | Outputs ready-to-paste `tsubasa://...` subscription links and a `yamabiko.toml` snippet right after install. |

---

## Advanced CLI Options

All options support scripted / CI-friendly unattended runs:

```bash
# Unattended install with IPv4-only mode (recommended to avoid IPv6 geo-routing / blocks)
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y --ip-mode ipv4

# Install with forced 64MB high-performance kernel tuning (default: auto; also supports lite / skip)
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y --tune high

# Standalone one-click kernel & NIC tuning (works on relays or any Linux VPS)
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) tune high

# Switch deployment preset without reinstalling (preserves password / IP mode / peers)
tsubasa mode
tsubasa mode multiport
tsubasa mode quic --port 443 --sni auto

# Switch IP protocol mode without reinstalling (ipv4 / dual / ipv6)
tsubasa ip ipv4
tsubasa ip dual
tsubasa ip ipv6

# Unattended multi-port install with custom domain, rate cap & high-BDP stream window
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y \
  --mode multiport \
  --port 15300-15307 \
  --host vpn.example.com \
  --max-rate 450M \
  --conn-window 128M

# Unattended QUIC disguise install with a fixed fallback site
bash <(curl -fsSL https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install -y \
  --mode quic \
  --port 443 \
  --sni www.fastly.com:443 \
  --host vps.example.com

# Use a GitHub mirror prefix (automatically saved and reused for future upgrades)
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/zepro911/tsubasa_wiki/main/install.sh) install \
  --mirror https://gh-proxy.com/

# Uninstall while preserving /etc/tsubasa config directory
tsubasa uninstall -y --keep-config
```

Show all flags and subcommands:

```bash
tsubasa --help
```

---

## Recommended Clients

Choose the client that best fits your devices — both support `tsubasa` Wire Protocol v2, `tsubasa://` subscription links, and high-speed `streams` mode:

| Client | Platforms | Highlights |
| :--- | :--- | :--- |
| **[AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko/releases)** *(Official)* | Windows · macOS · Linux | Official companion client by the `tsubasa` author. First to receive latest upstream features (e.g., `v313.43` 0-RTT speculative DNS, dynamic 16-site SNI rotation, desktop control panel, smart routing & TUN/SOCKS modes). |
| **[theslugger/yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger)** *(Recommended Community Client)* | **macOS · iOS (<15 MiB) · Android · Windows** | Fast-updating, well-crafted independent native multi-platform client (Swift + C SIMD on Apple, pure Kotlin/JVM on Android, Rust + GPUI on Windows — zero Go runtime / zero Electron). Tracks upstream Wire Protocol v2 & `v313.33+` features closely; ideal for iOS/Android mobile devices and lightweight native desktop use. |

### Quick Connection Steps

1. Download your preferred client above (**[yamabiko](https://github.com/AFK-in-RL/yamabiko/releases)** or **[yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger/releases)**).
2. Run `tsubasa link` on your server to print your `tsubasa://...` subscription link.
3. Paste/import the link directly into the client panel and connect.
4. Confirm `streams` mode is active (in `yamabiko` logs: **`the exit takes streams`**) for maximum throughput over lossy links.

> **Cloud Firewall / Security Group Notes**:
> - **Minimum exposure (recommended default)**: Open only your chosen listening port in your cloud provider's security group (default **UDP 443 + TCP 443**, or **UDP/TCP 15300-15307** in multi-port mode).
> - **Optional anti-blocking escape (`v313.33+`)**: Only if you have confirmed no other sensitive public UDP services bind `0.0.0.0` in `10000-32767`, you may additionally allow **UDP 10000-32767** to activate ~1-second free-port escape and automatic multi-port fan-out.

---

## Repository Structure

```text
tsubasa_wiki/
├── install.sh                    # Self-contained install / upgrade / tune / uninstall script
├── README.md                     # English documentation (default)
├── README.zh-CN.md               # Simplified Chinese documentation (简体中文文档)
├── HANDOFF.md                    # Architecture decisions, changelog & maintenance notes
└── templates/
    ├── exit.toml.template        # Best-practice server configuration template
    ├── tsubasa-tun.service       # Hardened systemd unit reference
    └── 99-tsubasa.conf           # Comprehensive Linux kernel tuning & hardening template
```

## System Requirements

- **OS**: Linux with `systemd` (Debian 11/12/13, Ubuntu 20.04/22.04/24.04, Rocky/Alma/RHEL 8/9+ recommended)
- **Architecture**: `amd64` (`x86_64`) or `arm64` (`aarch64`) — CPUs with AVX-512 + GFNI + VAES achieve peak crypto/FEC speed (check `fec gfni512` via `tsubasa status`)
- **Kernel**: `/dev/net/tun` and `root` privileges (enable TUN/TAP in your VPS panel for OpenVZ/LXC containers)

## Credits & License

- Upstream projects: [AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) and [AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko)
- Community native client: [theslugger/yamabiko-slugger](https://github.com/theslugger/yamabiko-slugger) (independent unofficial client, PolyForm Noncommercial 1.0.0)
- The scripts and documentation in this repository are provided for learning and personal deployment convenience; `tsubasa` itself is governed by its upstream `PolyForm-Noncommercial-1.0.0` license.
