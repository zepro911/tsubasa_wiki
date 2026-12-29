#!/usr/bin/env bash
# ==============================================================================
# tsubasa 一键安装 / 升级 / 卸载与运维管理脚本 (tsubasa_wiki)
#
# 原项目: https://github.com/AFK-in-RL/tsubasa
# 脚本仓库: https://github.com/zepro911/tsubasa_wiki
#
# 特性:
#   - 一键安装并将 tsubasa-tun 配置到最佳可用状态:
#       * streams = true (配合 yamabiko 走 TCP 流模式，高丢包线路性能提升数倍)
#       * fec = true (自适应 GF(256) 滑动窗口前向纠错 + HARQ)
#       * transport = "auto" (同时监听 UDP + Fake-TCP，UDP 受阻自动无感切换)
#       * gateway = true + multi = true + firewall = true (开箱即用多设备网关与防洪泛)
#       * 智能预设: QUIC/Chrome HTTP/3 伪装 (默认 443) 或 多端口跳跃抗丢包 (:15300-15307)
#       * 自动检测双栈 IPv6 并配置隧道 IPv6 转发
#       * 自动调优 Linux 内核网络栈 (BBR + fq + 64MB/内存自适应 TCP/UDP 缓冲 + 转发优化)
#       * 提供独立网络内核一键调优命令 `tsubasa tune` (auto/high/lite/status/reset)
#       * 密码隔离在 /etc/tsubasa/tun.env (chmod 600)，不出现在 ps 进程参数中
#       * 自动输出可直接粘贴进 yamabiko 的 tsubasa:// 订阅链接与配置片段
#   - 一键升级到最新官方内核:
#       * 自动获取最新 Release，严格校验 SHA256SUMS
#       * 安装前先执行 `-check` 配置验证，异常自动回滚旧版本
#       * 通过 `systemctl reload tsubasa-tun` (SIGHUP) 无感热重载，不断开现有 TCP 连接
#   - 一键彻底卸载:
#       * 优雅停止服务触发 tsubasa-tun 自动还原 NAT/路由/防火墙规则
#       * 清理二进制、systemd 服务、sysctl 优化及配置目录
# ==============================================================================

set -euo pipefail

# ------------------------------------------------------------------------------
# 全局常量
# ------------------------------------------------------------------------------
readonly SCRIPT_VERSION="1.3.0"
readonly UPSTREAM_REPO="AFK-in-RL/tsubasa"
readonly WIKI_REPO="zepro911/tsubasa_wiki"
readonly WIKI_RAW_URL="https://raw.githubusercontent.com/${WIKI_REPO}/main/install.sh"

readonly INSTALL_BIN_DIR="/usr/local/bin"
readonly SHORTCUT_BIN="/usr/local/bin/tsubasa"
readonly BINARIES=("tsubasa-tun" "tsubasa-server" "tsubasa-client" "tsubasa-middle")

readonly CONFIG_DIR="/etc/tsubasa"
readonly CONFIG_FILE="${CONFIG_DIR}/exit.toml"
readonly ENV_FILE="${CONFIG_DIR}/tun.env"
readonly PEERS_FILE="${CONFIG_DIR}/peers.toml"
readonly META_FILE="${CONFIG_DIR}/wiki-install.meta"

readonly SERVICE_NAME="tsubasa-tun"
readonly SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
readonly SERVICE_DROPIN_DIR="/etc/systemd/system/${SERVICE_NAME}.service.d"
readonly IP_DROPIN_FILE="${SERVICE_DROPIN_DIR}/ip-family.conf"
readonly PERF_DROPIN_FILE="${SERVICE_DROPIN_DIR}/perf.conf"
readonly SYSCTL_FILE="/etc/sysctl.d/99-tsubasa.conf"
readonly CONTROL_SOCK="/run/tsubasa-tun.sock"

# ------------------------------------------------------------------------------
# 运行时选项 (可通过命令行参数或环境变量覆盖)
# ------------------------------------------------------------------------------
ACTION=""
ACTION_ARG=""
AUTO_YES=0
KEEP_CONFIG=0
SKIP_VERIFY=0
OPT_MODE=""            # quic | multiport
OPT_IP_MODE=""         # ipv4 | dual | ipv6
OPT_PORT=""            # 例如 443 或 15300-15307
OPT_SNI=""             # 例如 auto (留空动态适配) 或 www.fastly.com:443
OPT_PASSWORD=""
OPT_HOST=""            # 服务器公网 IP 或域名
OPT_MAX_RATE=""        # 例如 500M
OPT_CONN_WINDOW=""     # 例如 128M (高 BDP 大内存机器可选)
OPT_TUNE=""            # auto | high | lite | skip
OPT_IPV6="auto"        # 兼容旧参数: auto | on | off
OPT_C2C=0
OPT_VERSION=""         # 指定版本号，例如 v313.43 或 313.43
GH_PROXY="${GH_PROXY:-}"

CLEANUP_PATHS=()
cleanup_all() {
    local p
    for p in "${CLEANUP_PATHS[@]:-}"; do
        if [[ -n "$p" && -e "$p" ]]; then
            rm -rf -- "$p" || true
        fi
    done
}
trap cleanup_all EXIT

# ------------------------------------------------------------------------------
# 终端颜色与日志工具
# ------------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_RED=$'\033[0;31m'
    C_GREEN=$'\033[0;32m'
    C_YELLOW=$'\033[0;33m'
    C_BLUE=$'\033[0;34m'
    C_CYAN=$'\033[0;36m'
    C_DIM=$'\033[2m'
else
    C_RESET='' C_BOLD='' C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_CYAN='' C_DIM=''
fi

info()    { printf "${C_CYAN}[INFO]${C_RESET} %s\n" "$*"; }
ok()      { printf "${C_GREEN}[ OK ]${C_RESET} %s\n" "$*"; }
warn()    { printf "${C_YELLOW}[WARN]${C_RESET} %s\n" "$*" >&2; }
err()     { printf "${C_RED}[ERR ]${C_RESET} %s\n" "$*" >&2; }
die()     { err "$*"; exit 1; }
section() { printf "\n${C_BOLD}${C_BLUE}==> %s${C_RESET}\n" "$*"; }

# ------------------------------------------------------------------------------
# 基础辅助函数
# ------------------------------------------------------------------------------
has_cmd() { command -v "$1" >/dev/null 2>&1; }

require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        die "请使用 root 权限运行此脚本（例如: sudo bash ...）。"
    fi
}

require_linux_systemd() {
    if [[ "$(uname -s)" != "Linux" ]]; then
        die "当前系统为 $(uname -s)，服务端一键安装仅支持 Linux。"
    fi
    if ! has_cmd systemctl || [[ ! -d /run/systemd/system ]]; then
        die "未检测到 systemd 运行环境，此一键脚本需要 systemd 来管理 tsubasa-tun 服务。"
    fi
}

detect_arch() {
    local m
    m="$(uname -m)"
    case "$m" in
        x86_64|amd64)  echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        *) die "不支持的 CPU 架构: ${m}（tsubasa Linux 官方仅发布 amd64 与 arm64）。" ;;
    esac
}

is_interactive() {
    [[ "$AUTO_YES" -eq 0 ]] || return 1
    ( : </dev/tty && : >/dev/tty ) 2>/dev/null
}

# 安全读取用户输入（支持 curl | bash 场景，从 /dev/tty 读取）
prompt_input() {
    local prompt="$1"
    local default_val="${2:-}"
    local result=""
    if ! is_interactive; then
        printf '%s' "$default_val"
        return 0
    fi
    if [[ -n "$default_val" ]]; then
        printf "${C_BOLD}%s${C_RESET} [默认: ${C_GREEN}%s${C_RESET}]: " "$prompt" "$default_val" >/dev/tty
    else
        printf "${C_BOLD}%s${C_RESET}: " "$prompt" >/dev/tty
    fi
    IFS= read -r result </dev/tty || true
    result="${result//$'\r'/}"
    if [[ -z "$result" ]]; then
        printf '%s' "$default_val"
    else
        printf '%s' "$result"
    fi
}

prompt_confirm() {
    local prompt="$1"
    local default_yes="${2:-Y}"
    if ! is_interactive; then
        [[ "${default_yes^^}" == "Y" ]]
        return
    fi
    local hint="Y/n"
    [[ "${default_yes^^}" != "Y" ]] && hint="y/N"
    local ans=""
    printf "${C_BOLD}%s${C_RESET} (%s): " "$prompt" "$hint" >/dev/tty
    IFS= read -r ans </dev/tty || true
    ans="${ans//$'\r'/}"
    if [[ -z "$ans" ]]; then
        [[ "${default_yes^^}" == "Y" ]]
    else
        [[ "${ans^^}" == "Y" || "${ans^^}" == "YES" ]]
    fi
}

# 给 GitHub URL 附加可选加速镜像前缀
gh_url() {
    local raw="$1"
    if [[ -n "$GH_PROXY" ]]; then
        local prefix="${GH_PROXY%/}/"
        printf '%s%s' "$prefix" "$raw"
    else
        printf '%s' "$raw"
    fi
}

# 生成强随机密码（URL 安全字符，避免 tsubasa:// 链接转义困扰）
gen_password() {
    if has_cmd openssl; then
        openssl rand -base64 24 | tr '+/' '-_' | tr -d '='
    else
        LC_ALL=C tr -dc 'A-Za-z0-9_-' </dev/urandom | head -c 32
    fi
}

# 单引号安全转义（用于写元数据文件，防止 source 时发生命令注入）
sq_escape() {
    local s="$1"
    s="${s//$'\r'/}"
    s="${s//$'\n'/}"
    printf "'%s'" "${s//\'/\'\\\'\'}"
}

# 严格参数格式校验（防止配置文件或命令行元字符注入）
validate_host_spec() {
    local v="$1"
    local re='^[]A-Za-z0-9._:[-]+$'
    [[ -n "$v" && "$v" =~ $re ]]
}

validate_rate_spec() {
    local v="$1"
    [[ -z "$v" || "$v" =~ ^[0-9]+([.][0-9]+)?[kKmMgG]?$ ]]
}

validate_size_spec() {
    local v="$1"
    [[ -z "$v" || "$v" =~ ^[0-9]+[kKmMgG]?$ ]]
}

validate_url_prefix() {
    local v="$1"
    [[ -z "$v" || "$v" =~ ^https?://[A-Za-z0-9._:/-]+$ ]]
}

# 写元数据文件，供升级、切换 IP 协议与导出链接复用
save_meta() {
    local host="$1" mode="$2" mirror="$3" ip_mode="${4:-${IP_MODE:-ipv4}}"
    mkdir -p "$CONFIG_DIR"
    {
        printf 'SERVER_HOST=%s\n' "$(sq_escape "$host")"
        printf 'PRESET_MODE=%s\n' "$(sq_escape "$mode")"
        printf 'IP_MODE=%s\n' "$(sq_escape "$ip_mode")"
        printf 'GH_PROXY_SAVED=%s\n' "$(sq_escape "$mirror")"
    } >"$META_FILE"
    chmod 600 "$META_FILE"
}

load_meta() {
    if [[ -f "$META_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$META_FILE" || true
        if [[ -z "$GH_PROXY" && -n "${GH_PROXY_SAVED:-}" ]]; then
            GH_PROXY="${GH_PROXY_SAVED}"
        fi
    fi
}

# 读取当前已安装版本
get_installed_version() {
    if [[ -x "${INSTALL_BIN_DIR}/tsubasa-tun" ]]; then
        local out
        out="$("${INSTALL_BIN_DIR}/tsubasa-tun" -version 2>/dev/null || true)"
        # 格式示例: tsubasa-tun 313.05 proto 2 fec gfni512
        printf '%s' "$out" | awk '{print $2}'
    fi
}

# 获取最新官方 Release 版本号（去除前缀 v），优先走重定向免 GitHub API 限流
get_latest_version() {
    local ver=""
    local effective_url=""
    effective_url="$(curl -fsSLI --connect-timeout 10 --max-time 20 -o /dev/null -w '%{url_effective}' \
        "$(gh_url "https://github.com/${UPSTREAM_REPO}/releases/latest")" 2>/dev/null || true)"
    if [[ -n "$effective_url" ]]; then
        ver="${effective_url##*/}"
        ver="${ver#v}"
    fi
    if [[ ! "$ver" =~ ^[0-9]+\.[0-9]+ ]]; then
        # 回退至 GitHub API
        local api_json=""
        api_json="$(curl -fsSL --connect-timeout 10 --max-time 20 \
            -H "Accept: application/vnd.github+json" \
            -H "User-Agent: tsubasa-wiki-installer" \
            "https://api.github.com/repos/${UPSTREAM_REPO}/releases/latest" 2>/dev/null || true)"
        ver="$(printf '%s' "$api_json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -n 1)"
    fi
    if [[ ! "$ver" =~ ^[0-9]+\.[0-9]+ ]]; then
        die "无法获取 ${UPSTREAM_REPO} 最新版本号，请检查网络或使用 --mirror 指定 GitHub 代理镜像。"
    fi
    printf '%s' "$ver"
}

# 校验端口是否被占用（返回 0 表示占用，1 表示空闲）
is_port_in_use() {
    local port="$1"
    if has_cmd ss; then
        ss -Hlntu 2>/dev/null | awk '{print $5}' | grep -Eq "(:|\])${port}$"
        return $?
    elif has_cmd netstat; then
        netstat -lntu 2>/dev/null | awk '{print $4}' | grep -Eq "(:|\])${port}$"
        return $?
    fi
    return 1
}

# 校验端口或端口段格式（支持 443 或 15300-15307，最多 64 个端口）
validate_port_spec() {
    local spec="$1"
    spec="${spec#:}"
    if [[ "$spec" =~ ^[0-9]+$ ]]; then
        (( spec >= 1 && spec <= 65535 )) || return 1
        return 0
    elif [[ "$spec" =~ ^([0-9]+)-([0-9]+)$ ]]; then
        local p1="${BASH_REMATCH[1]}" p2="${BASH_REMATCH[2]}"
        (( p1 >= 1 && p2 <= 65535 && p1 < p2 && (p2 - p1 + 1) <= 64 )) || return 1
        return 0
    fi
    return 1
}

# 检测公网 IPv4 / IPv6
detect_public_ipv4() {
    local ip=""
    for url in "https://api.ipify.org" "https://ipv4.icanhazip.com" "https://ifconfig.me/ip"; do
        ip="$(curl -4 -fsSL --connect-timeout 3 --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            printf '%s' "$ip"
            return 0
        fi
    done
    # 回退到默认出口网卡地址
    ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
    printf '%s' "$ip"
}

detect_public_ipv6() {
    if ! ip -6 route show default 2>/dev/null | grep -q .; then
        return 0
    fi
    local ip6=""
    for url in "https://api6.ipify.org" "https://ipv6.icanhazip.com" "https://ifconfig.me/ip"; do
        ip6="$(curl -6 -fsSL --connect-timeout 3 --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$ip6" == *:* ]]; then
            printf '%s' "$ip6"
            return 0
        fi
    done
    ip6="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
    if [[ "$ip6" == *:* ]]; then
        printf '%s' "$ip6"
    fi
    return 0
}

has_public_ipv6() {
    local ip6
    ip6="$(detect_public_ipv6)"
    [[ "$ip6" == *:* ]]
}

# 格式化主机与端口（IPv6 地址自动加方括号）
join_host_port() {
    local h="${1#[}"
    h="${h%]}"
    local p="$2"
    if [[ "$h" == *:* ]]; then
        printf '[%s]:%s' "$h" "$p"
    else
        printf '%s:%s' "$h" "$p"
    fi
}

# 读取当前生效的 IP 协议模式: ipv4 | dual | ipv6
get_current_ip_mode() {
    load_meta
    if [[ -f "$IP_DROPIN_FILE" ]] && grep -q '~AF_INET6' "$IP_DROPIN_FILE" 2>/dev/null; then
        echo "ipv4"
        return 0
    fi
    if [[ "${IP_MODE:-}" == "ipv6" || "${IP_MODE:-}" == "dual" || "${IP_MODE:-}" == "ipv4" ]]; then
        echo "$IP_MODE"
        return 0
    fi
    if [[ -f "$CONFIG_FILE" ]] && grep -q 'fd09::' "$CONFIG_FILE" 2>/dev/null; then
        echo "dual"
    else
        echo "ipv4"
    fi
}

# 读取当前生效的部署预设模式: quic | multiport
get_current_preset_mode() {
    if [[ -f "$CONFIG_FILE" ]]; then
        if grep -Eq '^[[:space:]]*look[[:space:]]*=[[:space:]]*"quic"' "$CONFIG_FILE" 2>/dev/null; then
            echo "quic"
        else
            echo "multiport"
        fi
        return 0
    fi
    load_meta
    if [[ "${PRESET_MODE:-}" == "multiport" ]]; then
        echo "multiport"
    else
        echo "quic"
    fi
}

# 应用或移除 systemd 进程调度与网卡启动自愈 drop-in（升级主 unit 时保留）
apply_perf_dropin() {
    local enable="${1:-on}"
    if [[ "$enable" == "off" ]]; then
        rm -f "$PERF_DROPIN_FILE"
        rmdir "$SERVICE_DROPIN_DIR" 2>/dev/null || true
        if has_cmd systemctl && [[ -d /run/systemd/system ]]; then
            systemctl daemon-reload 2>/dev/null || true
        fi
        return 0
    fi

    if ! has_cmd systemctl || [[ ! -d /run/systemd/system ]]; then
        return 0
    fi

    local nice_line=""
    if has_cmd nice && nice -n -10 true 2>/dev/null; then
        nice_line="Nice=-10"
    fi

    mkdir -p "$SERVICE_DROPIN_DIR"
    {
        printf '# 由 tsubasa_wiki 生成：调度优先级与网卡 GSO/GRO 启动持久化\n'
        printf '[Service]\n'
        if [[ -n "$nice_line" ]]; then
            printf '%s\n' "$nice_line"
        fi
        printf 'ExecStartPre=-%s tune nic\n' "$SHORTCUT_BIN"
    } >"$PERF_DROPIN_FILE"
    chmod 644 "$PERF_DROPIN_FILE"
    systemctl daemon-reload 2>/dev/null || true
}

# 应用或移除 systemd 进程级 IP 协议限制（升级时不会被主 unit 覆盖，且不影响宿主机 IPv6）
apply_ip_family_dropin() {
    local ip_mode="$1"
    if [[ "$ip_mode" == "ipv4" ]]; then
        mkdir -p "$SERVICE_DROPIN_DIR"
        cat >"$IP_DROPIN_FILE" <<'EOF'
# 由 tsubasa_wiki 生成：仅对 tsubasa-tun 进程屏蔽 IPv6 套接字
# 强制服务端接入与 streams 出站全部走 IPv4，不影响宿主机本身的 IPv6 网络
[Service]
RestrictAddressFamilies=~AF_INET6
EOF
        chmod 644 "$IP_DROPIN_FILE"
    else
        rm -f "$IP_DROPIN_FILE"
        rmdir "$SERVICE_DROPIN_DIR" 2>/dev/null || true
    fi
    systemctl daemon-reload
}

# 检测 CPU 硬件加速指令集
report_cpu_accel() {
    local flags=""
    if [[ -r /proc/cpuinfo ]]; then
        flags="$(grep -m1 -E '^(flags|Features)' /proc/cpuinfo || true)"
    fi
    if printf '%s' "$flags" | grep -qw avx512bw && printf '%s' "$flags" | grep -qw gfni && printf '%s' "$flags" | grep -qw vaes; then
        ok "CPU 支持 AVX-512 + GFNI + VAES（顶级硬件加速，tsubasa 加密与 FEC 性能拉满）"
    elif printf '%s' "$flags" | grep -qw avx2; then
        info "CPU 支持 AVX2 硬件加速"
    elif printf '%s' "$flags" | grep -qw asimd; then
        info "CPU 支持 ARM64 NEON 硬件加速"
    else
        info "CPU 将使用通用指令集内核运行"
    fi
}

# ------------------------------------------------------------------------------
# 依赖安装与环境准备
# ------------------------------------------------------------------------------
install_dependencies() {
    section "检查系统依赖与 TUN 设备"
    local missing=()
    has_cmd curl    || missing+=("curl")
    has_cmd tar     || missing+=("tar")
    has_cmd gzip    || missing+=("gzip")
    has_cmd openssl || missing+=("openssl")
    has_cmd ip      || missing+=("iproute2")

    # 优先确保有 nftables（tsubasa-tun 的防洪泛、Open-NAT、flowtable 快速转发均依赖 nft）
    local want_nft=0
    if ! has_cmd nft && ! has_cmd iptables; then
        missing+=("nftables")
    elif ! has_cmd nft; then
        warn "系统未安装 nftables（当前仅有 iptables），将尝试安装 nftables 以开启防洪泛与内核快速转发加速。"
        want_nft=1
    fi

    if [[ "${#missing[@]}" -gt 0 ]]; then
        info "正在自动安装缺失组件: ${missing[*]}"
        if has_cmd apt-get; then
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq
            apt-get install -y -qq "${missing[@]}" ca-certificates >/dev/null
        elif has_cmd dnf; then
            dnf install -y -q "${missing[@]}" ca-certificates >/dev/null
        elif has_cmd yum; then
            yum install -y -q "${missing[@]}" ca-certificates >/dev/null
        elif has_cmd pacman; then
            pacman -Sy --noconfirm --needed "${missing[@]}" ca-certificates >/dev/null
        elif has_cmd apk; then
            apk add --no-cache "${missing[@]}" ca-certificates >/dev/null
        else
            warn "无法自动识别包管理器，请手动安装: ${missing[*]}"
        fi
    fi

    if [[ "$want_nft" -eq 1 ]]; then
        if has_cmd apt-get; then
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -qq && apt-get install -y -qq nftables >/dev/null 2>&1 || true
        elif has_cmd dnf; then
            dnf install -y -q nftables >/dev/null 2>&1 || true
        elif has_cmd yum; then
            yum install -y -q nftables >/dev/null 2>&1 || true
        elif has_cmd pacman; then
            pacman -Sy --noconfirm --needed nftables >/dev/null 2>&1 || true
        fi
    fi

    # 尝试补充安装 ethtool（用于开启网卡 UDP GSO/GRO 硬件加速，缺失不阻塞安装）
    if ! has_cmd ethtool; then
        if has_cmd apt-get; then
            export DEBIAN_FRONTEND=noninteractive
            apt-get install -y -qq ethtool >/dev/null 2>&1 || true
        elif has_cmd dnf; then
            dnf install -y -q ethtool >/dev/null 2>&1 || true
        elif has_cmd yum; then
            yum install -y -q ethtool >/dev/null 2>&1 || true
        elif has_cmd pacman; then
            pacman -Sy --noconfirm --needed ethtool >/dev/null 2>&1 || true
        elif has_cmd apk; then
            apk add --no-cache ethtool >/dev/null 2>&1 || true
        fi
    fi

    # 检查并准备 /dev/net/tun
    if [[ ! -c /dev/net/tun ]]; then
        warn "未检测到 /dev/net/tun，尝试加载 tun 内核模块..."
        modprobe tun 2>/dev/null || true
        if [[ ! -c /dev/net/tun ]]; then
            mkdir -p /dev/net
            mknod /dev/net/tun c 10 200 2>/dev/null || true
            chmod 666 /dev/net/tun 2>/dev/null || true
        fi
    fi
    if [[ ! -c /dev/net/tun ]]; then
        die "无法启用 /dev/net/tun！如使用 OpenVZ / LXC 容器，请先在 VPS 控制面板开启 TUN/TAP 开关后重试。"
    fi
    ok "基础依赖与 /dev/net/tun 检查通过"
    report_cpu_accel
}

# ------------------------------------------------------------------------------
# Linux 内核网络一键调优 (BBR + fq + TCP/UDP 大缓冲 + 转发与连接栈优化)
# ------------------------------------------------------------------------------
get_total_mem_mb() {
    if [[ -r /proc/meminfo ]]; then
        awk '/^MemTotal:/ { printf "%d", int($2 / 1024); exit }' /proc/meminfo 2>/dev/null || echo "0"
    else
        echo "0"
    fi
}

read_sysctl_val() {
    local key="$1"
    local path="/proc/sys/${key//./\/}"
    if [[ -r "$path" ]]; then
        tr -s '[:space:]' ' ' <"$path" 2>/dev/null | sed 's/[[:space:]]*$//'
    else
        printf 'N/A'
    fi
}

warn_sysctl_overrides() {
    local f base conflicts=()
    if [[ -d /etc/sysctl.d ]]; then
        for f in /etc/sysctl.d/*.conf; do
            [[ -f "$f" ]] || continue
            base="$(basename "$f")"
            if [[ "$base" > "$(basename "$SYSCTL_FILE")" ]]; then
                if grep -Eq '^[[:space:]]*(net\.core\.(r|w)mem_max|net\.ipv4\.tcp_(r|w)mem|net\.ipv4\.tcp_congestion_control|net\.core\.default_qdisc)[[:space:]]*=' "$f" 2>/dev/null; then
                    conflicts+=("$f")
                fi
            fi
        done
    fi
    if [[ "${#conflicts[@]}" -gt 0 ]]; then
        warn "检测到以下 sysctl 文件加载顺序晚于 ${SYSCTL_FILE}，可能会覆盖部分网络参数:"
        for f in "${conflicts[@]}"; do
            warn "  - ${f}"
        done
    fi
}

# 检测默认公网出口网卡（排除 lo 与虚拟隧道网卡，严格白名单校验）
detect_wan_iface() {
    local dev=""
    if has_cmd ip; then
        dev="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}' || true)"
        if [[ -z "$dev" ]]; then
            dev="$(ip -6 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}' || true)"
        fi
    fi
    if [[ -n "$dev" && "$dev" =~ ^[A-Za-z0-9._:-]+$ && "$dev" != "lo" && "$dev" != tsub* && "$dev" != tun* && -d "/sys/class/net/${dev}" ]]; then
        printf '%s' "$dev"
    fi
}

# 现役公网网卡即时调优（不触发网卡 link reset：仅应用 fq 队列与安全 UDP GSO/GRO offload）
apply_nic_tuning() {
    local quiet="${1:-0}"
    local wan
    wan="$(detect_wan_iface)"
    if [[ -z "$wan" ]]; then
        [[ "$quiet" -eq 0 ]] && warn "未能识别默认公网网卡，跳过现役网卡队列与 offload 调优。"
        return 0
    fi

    # 1. 若系统已启用 BBR/fq，立即在现役网卡生效 fq 队列调度（无需重启）
    if has_cmd tc && [[ "$(read_sysctl_val net.core.default_qdisc)" == "fq" ]]; then
        if tc qdisc replace dev "$wan" root fq 2>/dev/null; then
            [[ "$quiet" -eq 0 ]] && ok "现役网卡 ${wan} 队列调度已即时切换为 fq（无需重启）"
        fi
    fi

    # 2. 容错开启网卡 GSO / GRO / TSO / UDP GSO & GRO 加速（不改动 ring size，避免网卡闪断）
    if has_cmd ethtool; then
        local enabled=() feat
        for feat in gso gro tso tx-udp-segmentation rx-udp-gro-forwarding; do
            if ethtool -K "$wan" "$feat" on >/dev/null 2>&1; then
                enabled+=("$feat")
            fi
        done
        if [[ "$quiet" -eq 0 ]]; then
            if [[ "${#enabled[@]}" -gt 0 ]]; then
                ok "网卡 ${wan} 硬件/协议栈卸载已启用: ${enabled[*]}"
            else
                info "网卡 ${wan} 当前环境不支持动态调整 offload（容器/虚拟网卡常见），已跳过。"
            fi
        fi
    else
        [[ "$quiet" -eq 0 ]] && info "未安装 ethtool，跳过网卡 UDP GSO/GRO 检查（可安装 ethtool 后执行 tsubasa tune nic）。"
    fi
}

show_sysctl_status() {
    section "Linux 内核网络调优与安全体检"
    local mem_mb
    mem_mb="$(get_total_mem_mb)"
    printf "  系统总内存:     ${C_CYAN}%s MB${C_RESET}\n" "${mem_mb:-未知}"
    if [[ -f "$SYSCTL_FILE" ]]; then
        local profile_tag
        profile_tag="$(sed -n 's/^# profile:[[:space:]]*//p' "$SYSCTL_FILE" | head -n 1)"
        printf "  调优配置文件:   ${C_GREEN}%s${C_RESET} (%s)\n" "$SYSCTL_FILE" "${profile_tag:-已存在}"
    else
        printf "  调优配置文件:   ${C_YELLOW}未生成${C_RESET} (%s)\n" "$SYSCTL_FILE"
    fi

    local rmem wmem rmem_mb wmem_mb
    rmem="$(read_sysctl_val net.core.rmem_max)"
    wmem="$(read_sysctl_val net.core.wmem_max)"
    if [[ "$rmem" =~ ^[0-9]+$ ]]; then
        rmem_mb="$(( rmem / 1048576 ))MB"
    else
        rmem_mb="N/A"
    fi
    if [[ "$wmem" =~ ^[0-9]+$ ]]; then
        wmem_mb="$(( wmem / 1048576 ))MB"
    else
        wmem_mb="N/A"
    fi

    printf "  拥塞控制/队列:  ${C_CYAN}%s${C_RESET} / ${C_CYAN}%s${C_RESET}\n" \
        "$(read_sysctl_val net.ipv4.tcp_congestion_control)" \
        "$(read_sysctl_val net.core.default_qdisc)"
    printf "  最大套接字缓冲: rmem_max=${C_CYAN}%s${C_RESET} (%s) | wmem_max=${C_CYAN}%s${C_RESET} (%s)\n" \
        "$rmem" "$rmem_mb" "$wmem" "$wmem_mb"
    printf "  TCP 缓冲范围:   tcp_rmem=[%s] | tcp_wmem=[%s]\n" \
        "$(read_sysctl_val net.ipv4.tcp_rmem)" \
        "$(read_sysctl_val net.ipv4.tcp_wmem)"
    printf "  UDP 最小缓冲:   udp_rmem_min=%s | udp_wmem_min=%s\n" \
        "$(read_sysctl_val net.ipv4.udp_rmem_min)" \
        "$(read_sysctl_val net.ipv4.udp_wmem_min)"
    printf "  文件句柄/端口:  fs.file-max=%s | ip_local_port_range=[%s]\n" \
        "$(read_sysctl_val fs.file-max)" \
        "$(read_sysctl_val net.ipv4.ip_local_port_range)"
    printf "  TCP 性能项:     slow_start_after_idle=%s | fastopen=%s | mtu_probing=%s | ecn=%s | sack=%s\n" \
        "$(read_sysctl_val net.ipv4.tcp_slow_start_after_idle)" \
        "$(read_sysctl_val net.ipv4.tcp_fastopen)" \
        "$(read_sysctl_val net.ipv4.tcp_mtu_probing)" \
        "$(read_sysctl_val net.ipv4.tcp_ecn)" \
        "$(read_sysctl_val net.ipv4.tcp_sack)"
    printf "  安全加固项:     syncookies=%s | rfc1337=%s | accept_redirects=%s | source_route=%s | route_localnet=%s\n" \
        "$(read_sysctl_val net.ipv4.tcp_syncookies)" \
        "$(read_sysctl_val net.ipv4.tcp_rfc1337)" \
        "$(read_sysctl_val net.ipv4.conf.all.accept_redirects)" \
        "$(read_sysctl_val net.ipv4.conf.all.accept_source_route)" \
        "$(read_sysctl_val net.ipv4.conf.all.route_localnet)"
    printf "  转发与路由项:   ipv4.ip_forward=%s | ipv6.forwarding=%s | ipv6.accept_ra=%s\n" \
        "$(read_sysctl_val net.ipv4.ip_forward)" \
        "$(read_sysctl_val net.ipv6.conf.all.forwarding)" \
        "$(read_sysctl_val net.ipv6.conf.all.accept_ra)"
    if [[ -r /proc/sys/net/netfilter/nf_conntrack_max ]]; then
        printf "  连接追踪表:     nf_conntrack=%s / %s | udp_timeout=%ss/%ss\n" \
            "$(read_sysctl_val net.netfilter.nf_conntrack_count)" \
            "$(read_sysctl_val net.netfilter.nf_conntrack_max)" \
            "$(read_sysctl_val net.netfilter.nf_conntrack_udp_timeout)" \
            "$(read_sysctl_val net.netfilter.nf_conntrack_udp_timeout_stream)"
    fi

    # 现役网卡实时状态体检（只读，不改动网卡状态）
    local wan
    wan="$(detect_wan_iface)"
    if [[ -n "$wan" ]]; then
        local qdisc_live="N/A" rx_drop="0"
        if has_cmd tc; then
            qdisc_live="$(tc qdisc show dev "$wan" 2>/dev/null | awk 'NR==1 {print $2}' || echo "N/A")"
        fi
        if [[ -r "/sys/class/net/${wan}/statistics/rx_dropped" ]]; then
            rx_drop="$(cat "/sys/class/net/${wan}/statistics/rx_dropped" 2>/dev/null || echo "0")"
        fi
        printf "  现役出口网卡:   ${C_CYAN}%s${C_RESET} | 实际 qdisc=${C_CYAN}%s${C_RESET} | rx_dropped=%s\n" \
            "$wan" "$qdisc_live" "$rx_drop"
        if has_cmd ethtool; then
            local kout gso_u gro_u
            kout="$(ethtool -k "$wan" 2>/dev/null || true)"
            gso_u="$(printf '%s\n' "$kout" | awk '/tx-udp-segmentation:/ {print $2; exit}')"
            gro_u="$(printf '%s\n' "$kout" | awk '/rx-udp-gro-forwarding:/ {print $2; exit}')"
            printf "  网卡 UDP 加速:  tx-udp-segmentation=%s | rx-udp-gro-forwarding=%s\n" \
                "${gso_u:-N/A}" "${gro_u:-N/A}"
            local gout rx_max rx_cur
            gout="$(ethtool -g "$wan" 2>/dev/null || true)"
            rx_max="$(printf '%s\n' "$gout" | awk '/Pre-set maximums:/{s=1;next} /Current hardware settings:/{s=0} s && /^RX:/{print $2; exit}')"
            rx_cur="$(printf '%s\n' "$gout" | awk '/Current hardware settings:/{s=1;next} s && /^RX:/{print $2; exit}')"
            if [[ -n "$rx_cur" && -n "$rx_max" ]]; then
                printf "  网卡 RX Ring:   当前=%s / 最大=%s\n" "$rx_cur" "$rx_max"
                if [[ "$rx_cur" =~ ^[0-9]+$ && "$rx_max" =~ ^[0-9]+$ && "$rx_drop" =~ ^[0-9]+$ ]] \
                    && (( rx_drop > 100 && rx_cur < rx_max && rx_max >= 1024 )); then
                    warn "网卡 ${wan} 存在较高 rx_dropped (${rx_drop})，如需可择机手动调大 Ring: ethtool -G ${wan} rx ${rx_max} tx ${rx_max}（可能短暂闪断 1 秒）"
                fi
            fi
        fi
    fi

    # 安全告警：检查 route_localnet 与临时端口下限
    if [[ "$(read_sysctl_val net.ipv4.conf.all.route_localnet)" == "1" ]]; then
        warn "安全提示: 检测到 net.ipv4.conf.all.route_localnet = 1（若无严格防火墙限制，存在二层网络访问本机 127.0.0.1 服务的风险 / CVE-2020-8558）；tsubasa 不需要此项。"
    fi
    local port_lo
    port_lo="$(read_sysctl_val net.ipv4.ip_local_port_range | awk '{print $1}')"
    if [[ "$port_lo" =~ ^[0-9]+$ ]] && (( port_lo < 32768 )); then
        warn "端口冲突提示: 当前 ip_local_port_range 起点为 ${port_lo} (<32768)，会与 tsubasa v313.33+ 的空闲逃逸端口段 (10000-32767) 重叠，建议保持 >=32768。"
    fi
    warn_sysctl_overrides
}

apply_sysctl_tuning() {
    local profile="${1:-auto}"
    if [[ "$profile" == "skip" ]]; then
        info "已按 --tune skip 跳过 Linux 内核网络调优。"
        return 0
    fi

    section "应用 Linux 内核网络性能优化与安全加固"
    local mem_mb
    mem_mb="$(get_total_mem_mb)"

    local buf_max=67108864
    local buf_label="64MB"
    local ct_max=262144
    local profile_desc=""

    # 按内存计算安全的 nf_conntrack 上限（每条约 320B 不可换出内核内存，防小鸡 OOM）
    if [[ "$mem_mb" =~ ^[0-9]+$ ]] && (( mem_mb >= 2048 )); then
        ct_max=524288
    elif [[ "$mem_mb" =~ ^[0-9]+$ ]] && (( mem_mb > 0 && mem_mb < 1024 )); then
        ct_max=131072
    else
        ct_max=262144
    fi

    case "$profile" in
        high|64m|full)
            profile="high"
            buf_max=67108864
            buf_label="64MB"
            profile_desc="高性能满血档 (64MB TCP/UDP 缓冲 + 全套协议栈/转发/conntrack 优化 + 安全加固)"
            ;;
        lite|8m|basic)
            profile="lite"
            buf_max=8388608
            buf_label="8MB"
            ct_max=131072
            profile_desc="轻量保守档 (8MB UDP 缓冲 + BBR + 基础转发 + 安全加固，适合极小内存)"
            ;;
        auto|"")
            profile="auto"
            if [[ "$mem_mb" =~ ^[0-9]+$ ]] && (( mem_mb > 0 && mem_mb < 768 )); then
                buf_max=16777216
                buf_label="16MB"
            elif [[ "$mem_mb" =~ ^[0-9]+$ ]] && (( mem_mb >= 768 && mem_mb < 1536 )); then
                buf_max=33554432
                buf_label="32MB"
            else
                buf_max=67108864
                buf_label="64MB"
            fi
            profile_desc="智能自适应档 (系统内存 ${mem_mb:-未知}MB -> ${buf_label} TCP/UDP 缓冲 + 全套协议栈/conntrack 优化 + 安全加固)"
            ;;
        *)
            die "无效的网络调优档位: ${profile}（可选: auto | high | lite | skip）。"
            ;;
    esac
    info "调优方案: ${profile_desc}"

    # 1. BBR + fq 探测
    local bbr_block=""
    modprobe tcp_bbr 2>/dev/null || true
    if [[ -r /proc/sys/net/ipv4/tcp_available_congestion_control ]] \
        && grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
        bbr_block=$'\n# 拥塞控制与队列调度 (fq + BBR)\nnet.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr'
        ok "检测到内核支持 BBR，将开启 fq + BBR 拥塞控制"
    else
        warn "当前内核未启用 tcp_bbr，将跳过 BBR 配置并应用其余网络调优项"
    fi

    # 2. nf_conntrack 连接追踪表调优（仅内核已加载 conntrack 时写入，防大并发/扫描表满丢包）
    local conntrack_block=""
    if [[ -e /proc/sys/net/netfilter/nf_conntrack_max ]]; then
        conntrack_block=$'\n# 连接追踪表扩容与短超时回收（保障 nftables 防洪泛 / Open-NAT / flowtable 稳定不表满）'
        conntrack_block+=$'\n'"net.netfilter.nf_conntrack_max = ${ct_max}"
        conntrack_block+=$'\nnet.netfilter.nf_conntrack_udp_timeout = 30'
        conntrack_block+=$'\nnet.netfilter.nf_conntrack_udp_timeout_stream = 120'
        conntrack_block+=$'\nnet.netfilter.nf_conntrack_tcp_timeout_time_wait = 30'
        conntrack_block+=$'\nnet.netfilter.nf_conntrack_tcp_timeout_fin_wait = 30'
        conntrack_block+=$'\nnet.netfilter.nf_conntrack_tcp_timeout_close_wait = 30'
    fi

    # 3. IPv6 转发与防 RA 断网保护 + 安全加固（仅在内核开启 IPv6 时写入）
    local ipv6_block=""
    if [[ -e /proc/sys/net/ipv6/conf/all/forwarding ]]; then
        local v6_ra_iface=""
        if has_cmd ip; then
            v6_ra_iface="$(ip -6 route show default 2>/dev/null | awk '/proto ra/ {for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}' || true)"
        fi
        ipv6_block=$'\n# IPv6 安全加固与转发优化（配合 accept_ra = 2，避免 SLAAC/RA 获取 IPv6 网关的 VPS 开启转发后丢失默认路由）'
        ipv6_block+=$'\nnet.ipv6.conf.all.accept_redirects = 0'
        ipv6_block+=$'\nnet.ipv6.conf.default.accept_redirects = 0'
        ipv6_block+=$'\nnet.ipv6.conf.all.accept_source_route = 0'
        ipv6_block+=$'\nnet.ipv6.conf.default.accept_source_route = 0'
        ipv6_block+=$'\nnet.ipv6.conf.all.accept_ra = 2'
        ipv6_block+=$'\nnet.ipv6.conf.default.accept_ra = 2'
        if [[ -n "$v6_ra_iface" && "$v6_ra_iface" =~ ^[A-Za-z0-9._:-]+$ && -e "/proc/sys/net/ipv6/conf/${v6_ra_iface}/accept_ra" ]]; then
            ipv6_block+=$'\n'"net.ipv6.conf.${v6_ra_iface}.accept_ra = 2"
        fi
        ipv6_block+=$'\nnet.ipv6.conf.all.forwarding = 1\nnet.ipv6.conf.default.forwarding = 1'
    fi

    mkdir -p "$(dirname "$SYSCTL_FILE")"

    if [[ "$profile" == "lite" ]]; then
        cat >"$SYSCTL_FILE" <<EOF
# 由 tsubasa_wiki 一键脚本生成 — Linux 内核网络优化与安全加固
# profile: lite (8MB)
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.core.netdev_max_backlog = 16384
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.ip_local_port_range = 32768 65535
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_rfc1337 = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.ip_forward = 1
net.ipv4.conf.all.forwarding = 1
net.ipv4.conf.default.forwarding = 1${bbr_block}${conntrack_block}${ipv6_block}
EOF
    else
        cat >"$SYSCTL_FILE" <<EOF
# 由 tsubasa_wiki 一键脚本生成 — Linux 内核网络全面调优与安全加固
# profile: ${profile} (${buf_label})

# 系统全局文件句柄上限与出站临时端口段（起点保持 32768，严格避开 tsubasa 10000-32767 空闲逃逸端口池）
fs.file-max = 6815744
net.ipv4.ip_local_port_range = 32768 65535

# TCP 协议栈性能调优（空闲不重置慢启动 / TFO / MTU 探测 / SACK / 窗口缩放 / ECN=2 / 不缓存过期指标）
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_no_metrics_save = 1
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_sack = 1
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_adv_win_scale = 1
net.ipv4.tcp_moderate_rcvbuf = 1
net.ipv4.tcp_ecn = 2

# 网关安全加固（防 SYN 洪泛 / TIME-WAIT 暗杀 / ICMP 重定向劫持 / 源路由欺骗；不开启高危 route_localnet）
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_rfc1337 = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0

# TCP / UDP 套接字缓冲区、软中断预算与监听队列优化（${buf_label} 上限）
net.core.rmem_max = ${buf_max}
net.core.wmem_max = ${buf_max}
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.core.netdev_max_backlog = 16384
net.core.netdev_budget = 600
net.core.netdev_budget_usecs = 8000
net.core.somaxconn = 32768
net.ipv4.tcp_max_syn_backlog = 16384
net.ipv4.tcp_rmem = 8192 174760 ${buf_max}
net.ipv4.tcp_wmem = 8192 174760 ${buf_max}
net.ipv4.udp_rmem_min = 8192
net.ipv4.udp_wmem_min = 8192

# IPv4 转发（适用于 TUN 网关与中转）
net.ipv4.ip_forward = 1
net.ipv4.conf.all.forwarding = 1
net.ipv4.conf.default.forwarding = 1${bbr_block}${conntrack_block}${ipv6_block}
EOF
    fi
    chmod 644 "$SYSCTL_FILE"

    if sysctl --system >/dev/null 2>&1; then
        ok "内核网络调优参数已通过 sysctl --system 生效 (${SYSCTL_FILE})"
    elif sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1; then
        ok "内核网络调优参数已生效 (${SYSCTL_FILE})"
    else
        warn "部分内核参数在当前容器环境下可能为只读，已跳过只读项并应用其余可写参数。"
    fi

    # 即时生效现役网卡 fq 队列与 UDP GSO/GRO 卸载
    apply_nic_tuning 0

    # 若 tsubasa-tun 服务已安装，同步写入调度优先级与重启自愈 drop-in
    if [[ -f "$SERVICE_FILE" ]]; then
        apply_perf_dropin on
    fi

    # 打印关键生效值以便直观确认
    local cur_rmem cur_cc cur_qdisc cur_fwd cur_ssai
    cur_rmem="$(read_sysctl_val net.core.rmem_max)"
    cur_cc="$(read_sysctl_val net.ipv4.tcp_congestion_control)"
    cur_qdisc="$(read_sysctl_val net.core.default_qdisc)"
    cur_fwd="$(read_sysctl_val net.ipv4.ip_forward)"
    cur_ssai="$(read_sysctl_val net.ipv4.tcp_slow_start_after_idle)"
    info "已生效摘要: rmem_max=${cur_rmem} | qdisc=${cur_qdisc} | cc=${cur_cc} | slow_start_after_idle=${cur_ssai} | ip_forward=${cur_fwd}"
    warn_sysctl_overrides
}

reset_sysctl_tuning() {
    section "恢复系统默认内核网络参数"
    if [[ -f "$SYSCTL_FILE" ]]; then
        rm -f "$SYSCTL_FILE"
        sysctl --system >/dev/null 2>&1 || true
        ok "已移除 ${SYSCTL_FILE} 并重新加载系统默认 sysctl 配置（部分动态项需重启后完全还原）。"
    else
        info "未找到 ${SYSCTL_FILE}，当前无需清理。"
    fi
    if [[ -f "$PERF_DROPIN_FILE" ]]; then
        apply_perf_dropin off
        ok "已移除进程调度优化 drop-in (${PERF_DROPIN_FILE})"
    fi
}

# 独立网络内核一键调优入口（tsubasa tune，无需安装 tsubasa 也可单独运行）
do_tune() {
    require_root
    if [[ "$(uname -s)" != "Linux" ]]; then
        die "当前系统为 $(uname -s)，Linux 内核网络调优仅支持 Linux。"
    fi

    local sub="${1:-${OPT_TUNE}}"
    if [[ -z "$sub" ]]; then
        if is_interactive; then
            show_sysctl_status
            local mem_mb rec_buf="64MB"
            mem_mb="$(get_total_mem_mb)"
            if [[ "$mem_mb" =~ ^[0-9]+$ ]] && (( mem_mb > 0 && mem_mb < 768 )); then
                rec_buf="16MB"
            elif [[ "$mem_mb" =~ ^[0-9]+$ ]] && (( mem_mb >= 768 && mem_mb < 1536 )); then
                rec_buf="32MB"
            fi

            section "Linux 网络内核一键调优（性能 + 安全加固）"
            {
                printf "  ${C_GREEN}1)${C_RESET} ${C_BOLD}智能自适应一键调优${C_RESET} [auto]   — 推荐：按本机内存(%sMB -> %s缓冲) + BBR/fq + 网卡GSO/GRO + conntrack + 安全加固\n" "${mem_mb:-未知}" "$rec_buf"
                printf "  ${C_CYAN}2)${C_RESET} ${C_BOLD}满血 64MB 高性能调优${C_RESET} [high]   — 强制 64MB TCP/UDP 缓冲 + 全套协议栈/网卡卸载/conntrack 优化 + 安全加固\n"
                printf "  ${C_CYAN}3)${C_RESET} ${C_BOLD}轻量 8MB 保守调优${C_RESET}    [lite]   — 8MB UDP 缓冲 + BBR/fq + 基础转发 + 安全加固（极低内存小鸡/容器）\n"
                printf "  ${C_CYAN}4)${C_RESET} ${C_BOLD}仅刷新现役网卡加速${C_RESET}   [nic]    — 即时应用 fq 队列与 UDP GSO/GRO 卸载（不改 sysctl 文件）\n"
                printf "  ${C_CYAN}5)${C_RESET} ${C_BOLD}仅查看当前体检报告${C_RESET}   [status] — 查看内核参数、网卡加速、丢包统计与安全提示\n"
                printf "  ${C_YELLOW}6)${C_RESET} ${C_BOLD}恢复系统默认配置${C_RESET}     [reset]  — 移除 %s 与调度 drop-in\n" "$SYSCTL_FILE"
                printf "  ${C_DIM}0)${C_RESET} 取消返回\n\n"
            } >/dev/tty

            local sel
            while true; do
                sel="$(prompt_input "请选择调优选项 (1=智能自适应 / 2=满血64MB / 3=轻量8MB / 4=网卡加速 / 5=查看状态 / 6=恢复默认 / 0=取消)" "1")"
                case "$sel" in
                    1|auto)          sub="auto"; break ;;
                    2|high|64m|full) sub="high"; break ;;
                    3|lite|8m|basic) sub="lite"; break ;;
                    4|nic)           sub="nic"; break ;;
                    5|status)        sub="status"; break ;;
                    6|reset)         sub="reset"; break ;;
                    0|"")            info "已取消网络调优。"; return 0 ;;
                    *)               warn "无效选项: ${sel}，请输入 1-6 或 0。" ;;
                esac
            done
        else
            sub="auto"
        fi
    fi

    case "$sub" in
        auto|high|64m|full|lite|8m|basic)
            apply_sysctl_tuning "$sub"
            ;;
        nic)
            apply_nic_tuning 1
            ;;
        status)
            show_sysctl_status
            ;;
        reset)
            if prompt_confirm "确定要移除 ${SYSCTL_FILE} 并恢复系统默认 sysctl 配置吗？" "N"; then
                reset_sysctl_tuning
            else
                info "已取消。"
            fi
            ;;
        *)
            die "无效的 tune 子命令: ${sub}（可选: auto | high | lite | nic | status | reset）。"
            ;;
    esac
}

# ------------------------------------------------------------------------------
# 下载、严格 SHA256 校验并原子替换官方二进制
# ------------------------------------------------------------------------------
verify_sha256() {
    local file="$1"
    local expected="$2"
    local actual=""
    if has_cmd sha256sum; then
        actual="$(sha256sum "$file" | awk '{print $1}')"
    elif has_cmd shasum; then
        actual="$(shasum -a 256 "$file" | awk '{print $1}')"
    elif has_cmd openssl; then
        actual="$(openssl dgst -sha256 "$file" | awk '{print $NF}')"
    else
        warn "系统缺少 sha256sum/shasum/openssl，跳过 SHA256 校验。"
        return 0
    fi
    if [[ "${actual,,}" != "${expected,,}" ]]; then
        err "SHA256 校验失败!"
        err "  期望: ${expected}"
        err "  实际: ${actual}"
        return 1
    fi
    ok "SHA256 校验通过: ${actual:0:16}..."
}

install_systemd_unit() {
    local src_unit="${1:-}"
    if [[ -n "$src_unit" && -f "$src_unit" ]]; then
        install -m 644 "$src_unit" "$SERVICE_FILE"
    else
        cat >"$SERVICE_FILE" <<'EOF'
# tsubasa-tun — full-IP VPN & streams exit server (Linux)
[Unit]
Description=tsubasa TUN VPN (full-IP over size-window-dodging transport)
Documentation=https://github.com/AFK-in-RL/tsubasa
After=network-online.target
Wants=network-online.target

[Service]
Type=exec
EnvironmentFile=/etc/tsubasa/tun.env
ExecStart=/usr/local/bin/tsubasa-tun $TSUBASA_FLAGS
ExecReload=/bin/kill -HUP $MAINPID
Restart=on-failure
RestartSec=5s
KillSignal=SIGTERM
TimeoutStopSec=20s
LimitNOFILE=1048576

AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE CAP_CHOWN
DeviceAllow=/dev/net/tun rw
NoNewPrivileges=yes
ProtectHome=yes
ProtectControlGroups=yes
RestrictNamespaces=yes
LockPersonality=yes

[Install]
WantedBy=multi-user.target
EOF
        chmod 644 "$SERVICE_FILE"
    fi
    systemctl daemon-reload
}

# 下载指定版本并安装到 /usr/local/bin，同时支持传入备份目录用于失败回滚
download_and_install_release() {
    local version="$1"
    local backup_dir="${2:-}"
    local arch
    arch="$(detect_arch)"

    local archive="tsubasa-${version}-linux-${arch}.tar.gz"
    local sums_file="SHA256SUMS-${version}"
    local base_url="https://github.com/${UPSTREAM_REPO}/releases/download/v${version}"

    local tmpdir
    tmpdir="$(mktemp -d)"
    CLEANUP_PATHS+=("$tmpdir")

    info "正在下载 tsubasa v${version} (${arch})..."
    curl -fL --progress-bar --connect-timeout 15 --max-time 300 \
        "$(gh_url "${base_url}/${archive}")" -o "${tmpdir}/${archive}" \
        || die "下载 ${archive} 失败，请检查网络或尝试 --mirror。"

    info "正在下载并校验 ${sums_file}..."
    if curl -fsSL --connect-timeout 15 --max-time 60 \
        "$(gh_url "${base_url}/${sums_file}")" -o "${tmpdir}/${sums_file}"; then
        local expected_sum
        expected_sum="$(awk -v f="$archive" '{name=$2; sub(/^\*/, "", name); if (name==f) {print $1; exit}}' "${tmpdir}/${sums_file}")"
        if [[ -n "$expected_sum" ]]; then
            verify_sha256 "${tmpdir}/${archive}" "$expected_sum" || die "安装包完整性校验未通过，已中止安装。"
        elif [[ "$SKIP_VERIFY" -eq 1 ]]; then
            warn "在 ${sums_file} 中未找到 ${archive} 的校验记录，已按 --skip-verify 跳过。"
        else
            die "在 ${sums_file} 中未找到 ${archive} 的校验记录！为防篡改已中止安装（如确需跳过请传 --skip-verify）。"
        fi
    elif [[ "$SKIP_VERIFY" -eq 1 ]]; then
        warn "未能下载 ${sums_file}，已按 --skip-verify 跳过校验。"
    else
        die "未能下载 ${sums_file}！为防镜像篡改或降级攻击已中止安装（请检查网络或更换可信镜像）。"
    fi

    tar -xzf "${tmpdir}/${archive}" -C "$tmpdir" || die "解压 ${archive} 失败。"

    local extract_dir="${tmpdir}/tsubasa-${version}-linux-${arch}"
    if [[ ! -d "$extract_dir" ]]; then
        # 兼容可能不同的顶层目录名
        extract_dir="$(find "$tmpdir" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    fi
    [[ -x "${extract_dir}/tsubasa-tun" ]] || die "压缩包中未找到可执行的 tsubasa-tun 程序。"

    # 备份旧二进制（用于升级失败时自动回滚）
    if [[ -n "$backup_dir" ]]; then
        mkdir -p "$backup_dir"
        for bin in "${BINARIES[@]}"; do
            if [[ -f "${INSTALL_BIN_DIR}/${bin}" ]]; then
                cp -a "${INSTALL_BIN_DIR}/${bin}" "${backup_dir}/${bin}"
            fi
        done
    fi

    # 原子替换（先写入 .new 再 mv 覆盖，避免运行中触发 Text file busy 并支持 SIGHUP 无感热重载）
    for bin in "${BINARIES[@]}"; do
        if [[ -f "${extract_dir}/${bin}" ]]; then
            install -m 755 "${extract_dir}/${bin}" "${INSTALL_BIN_DIR}/${bin}.new"
            mv -f "${INSTALL_BIN_DIR}/${bin}.new" "${INSTALL_BIN_DIR}/${bin}"
        fi
    done

    # 同步最新官方 systemd unit
    install_systemd_unit "${extract_dir}/deploy/systemd/tsubasa-tun.service"

    local ver_info
    ver_info="$("${INSTALL_BIN_DIR}/tsubasa-tun" -version 2>/dev/null || echo "tsubasa-tun ${version}")"
    rm -rf -- "$tmpdir"
    ok "内核已安装: ${ver_info}"
}

# 安装 / 更新快捷管理命令 /usr/local/bin/tsubasa
install_shortcut_script() {
    local self_path="${BASH_SOURCE[0]:-}"
    if [[ -n "$self_path" && -f "$self_path" && "$self_path" != /dev/fd/* && "$self_path" != /proc/self/fd/* ]]; then
        if [[ "$(readlink -f "$self_path" 2>/dev/null || echo "$self_path")" != "$SHORTCUT_BIN" ]]; then
            install -m 755 "$self_path" "$SHORTCUT_BIN"
        fi
    else
        # 通过 curl | bash 运行时，从仓库同步脚本到 /usr/local/bin/tsubasa
        if curl -fsSL --connect-timeout 10 --max-time 30 "$(gh_url "$WIKI_RAW_URL")" -o "${SHORTCUT_BIN}.new" 2>/dev/null; then
            chmod 755 "${SHORTCUT_BIN}.new"
            mv -f "${SHORTCUT_BIN}.new" "$SHORTCUT_BIN"
        else
            rm -f "${SHORTCUT_BIN}.new"
            warn "无法从 ${WIKI_REPO} 缓存快捷命令 ${SHORTCUT_BIN}（不影响 tsubasa 正常运行）。"
            return 0
        fi
    fi
    ok "已安装管理快捷命令: 输入 ${C_GREEN}tsubasa${C_RESET} 即可随时打开运维菜单"
}

# 安全读取 /etc/tsubasa/tun.env 中的密码（避免 source 误把未加引号的 TSUBASA_FLAGS 当命令执行）
read_env_password() {
    [[ -f "$ENV_FILE" ]] || return 0
    sed -n 's/^[[:space:]]*TSUBASA_PASSWORD=//p' "$ENV_FILE" | head -n 1 | tr -d "\"'\r"
}

# 验证配置是否可通过 tsubasa-tun -check（可选传入待验证的临时配置文件路径）
check_current_config() {
    local cfg="${1:-$CONFIG_FILE}"
    [[ -f "$cfg" && -f "$ENV_FILE" ]] || return 1
    local pw
    pw="$(read_env_password)"
    TSUBASA_PASSWORD="$pw" "${INSTALL_BIN_DIR}/tsubasa-tun" -config "$cfg" -check
}

# ------------------------------------------------------------------------------
# 一键安装并配置到最佳可用状态
# ------------------------------------------------------------------------------
do_install() {
    require_root
    require_linux_systemd
    load_meta

    section "tsubasa 一键安装与最佳状态配置"
    local target_ver="${OPT_VERSION#v}"
    if [[ -z "$target_ver" ]]; then
        info "正在查询 ${UPSTREAM_REPO} 最新正式版内核..."
        target_ver="$(get_latest_version)"
    fi
    ok "目标内核版本: v${target_ver}"

    # 1. 依赖与内核调优
    install_dependencies
    apply_sysctl_tuning "${OPT_TUNE:-auto}"

    # 2. 选择最佳预设模式（默认检测 443 端口是否空闲）
    section "配置服务端参数（已默认启用最佳性能选项）"
    local preset="${OPT_MODE}"
    local port443_busy=0
    if is_port_in_use 443; then
        port443_busy=1
    fi

    if [[ -z "$preset" ]]; then
        local default_choice="1"
        if [[ "$port443_busy" -eq 1 ]]; then
            warn "检测到本机 443 端口已被其他程序占用，默认推荐使用【模式 2: 多端口跳跃高吞吐模式】。"
            default_choice="2"
        fi
        if is_interactive; then
            {
                printf "\n${C_BOLD}请选择部署预设模式${C_RESET}（两种模式均已开启 streams 流模式 + FEC 纠错 + UDP/Fake-TCP 自动切换）:\n"
                printf "  ${C_GREEN}1)${C_RESET} ${C_BOLD}QUIC/Chrome HTTP/3 深度伪装模式${C_RESET} (推荐，默认 443 端口 + 主动探测回落真实站点)\n"
                printf "  ${C_CYAN}2)${C_RESET} ${C_BOLD}多端口跳跃抗丢包增强模式${C_RESET} (默认 15300-15307 端口段 + 加密混淆，避免单端口限速/封锁)\n\n"
            } >/dev/tty
            local choice
            choice="$(prompt_input "请选择部署模式 (1=QUIC伪装 / 2=多端口跳跃)" "$default_choice")"
            case "$choice" in
                2|multiport) preset="multiport" ;;
                *)           preset="quic" ;;
            esac
        else
            [[ "$default_choice" == "2" ]] && preset="multiport" || preset="quic"
        fi
    fi

    # 3. 监听端口
    local listen_port="${OPT_PORT#:}"
    if [[ -z "$listen_port" ]]; then
        if [[ "$preset" == "quic" ]]; then
            if [[ "$port443_busy" -eq 1 ]]; then
                listen_port="$(prompt_input "443 端口被占用，请输入其他空闲端口（或换用端口段如 15300-15307）" "8443")"
            else
                listen_port="$(prompt_input "监听端口（QUIC 伪装强烈推荐 443）" "443")"
            fi
        else
            listen_port="$(prompt_input "监听端口或端口段（最多 64 个端口，推荐 15300-15307）" "15300-15307")"
        fi
    fi
    listen_port="${listen_port#:}"
    validate_port_spec "$listen_port" || die "无效的端口或端口段: ${listen_port}（单端口 1-65535，或端口段如 15300-15307 且不超过 64 个端口）。"

    # 4. QUIC 伪装回落站点（仅 quic 模式；v313.33+ 留空可启用动态多路径 16 站点自动轮换与 1 秒阻断逃逸）
    local look_site="${OPT_SNI}"
    if [[ "$preset" == "quic" ]]; then
        if [[ -z "$look_site" ]]; then
            if is_interactive; then
                {
                    printf "\n${C_BOLD}请选择 QUIC/TLS 伪装与主动探测回落策略${C_RESET}（v313.33+ 留空可自动适配客户端多路径动态 SNI）:\n"
                    printf "  ${C_GREEN}1)${C_RESET} ${C_BOLD}动态多站点自动适配${C_RESET} (推荐，留空 look-site：自动跟随客户端 16 个 HTTP/3 站点与 1 秒阻断逃逸)\n"
                    printf "  ${C_CYAN}2)${C_RESET} www.fastly.com:443        (固定回落站点，全球 CDN 低延迟)\n"
                    printf "  ${C_CYAN}3)${C_RESET} developer.mozilla.org:443\n"
                    printf "  ${C_CYAN}4)${C_RESET} www.shopify.com:443\n"
                    printf "  ${C_CYAN}5)${C_RESET} caddyserver.com:443\n"
                    printf "  或直接输入自定义域名（如 example.com 或 example.com:443）\n\n"
                } >/dev/tty
                local sni_in
                sni_in="$(prompt_input "请选择策略编号 (1=动态自动适配 / 2=fastly / 3=mozilla / 4=shopify / 5=caddy) 或输入域名" "1")"
                case "$sni_in" in
                    1|""|auto|none) look_site="" ;;
                    2)              look_site="www.fastly.com:443" ;;
                    3)              look_site="developer.mozilla.org:443" ;;
                    4)              look_site="www.shopify.com:443" ;;
                    5)              look_site="caddyserver.com:443" ;;
                    *)              look_site="$sni_in" ;;
                esac
            else
                look_site=""
            fi
        elif [[ "$look_site" == "auto" || "$look_site" == "none" ]]; then
            look_site=""
        fi
        # 若指定了固定回落站点，校验格式并补全 :443
        if [[ -n "$look_site" ]]; then
            if [[ "$look_site" != *:* ]]; then
                look_site="${look_site}:443"
            fi
            validate_host_spec "$look_site" || die "无效的回落站点格式: ${look_site}"
        fi
    fi

    # 5. 选择 IP 协议模式（ipv4 | dual | ipv6）
    info "正在检测本机公网 IPv4 / IPv6 地址..."
    local detected_v4 detected_v6
    detected_v4="$(detect_public_ipv4)"
    detected_v6="$(detect_public_ipv6)"

    local ip_mode="${OPT_IP_MODE}"
    if [[ -z "$ip_mode" ]]; then
        case "$OPT_IPV6" in
            on|true|1)   ip_mode="dual" ;;
            off|false|0) ip_mode="ipv4" ;;
        esac
    fi

    if [[ -z "$ip_mode" ]]; then
        local default_ip_choice="1"
        [[ -z "$detected_v4" && -n "$detected_v6" ]] && default_ip_choice="3"
        if is_interactive; then
            {
                printf "\n${C_BOLD}请选择 IP 协议模式${C_RESET}（本机检测: IPv4=${C_CYAN}%s${C_RESET} | IPv6=${C_CYAN}%s${C_RESET}）:\n" "${detected_v4:-无}" "${detected_v6:-无}"
                printf "  ${C_GREEN}1)${C_RESET} ${C_BOLD}仅 IPv4${C_RESET}       [ipv4] — 推荐：强制接入与 streams 出站全部走 IPv4，避免 IPv6 风控/送中（不影响宿主机 IPv6）\n"
                printf "  ${C_CYAN}2)${C_RESET} ${C_BOLD}IPv4+IPv6双栈${C_RESET} [dual] — 同时支持 v4/v6 接入与隧道双栈（双栈 VPS 访问外部双栈网站默认优先走 IPv6）\n"
                printf "  ${C_CYAN}3)${C_RESET} ${C_BOLD}IPv6 优先接入${C_RESET} [ipv6] — 生成公网 IPv6 订阅链接供客户端直连，同时开启隧道双栈出站\n\n"
            } >/dev/tty
            local ip_choice
            while true; do
                ip_choice="$(prompt_input "请选择 IP 协议模式 (1=仅IPv4 / 2=IPv4+IPv6双栈 / 3=IPv6优先)" "$default_ip_choice")"
                case "$ip_choice" in
                    1|ipv4|v4)   ip_mode="ipv4"; break ;;
                    2|dual)      ip_mode="dual"; break ;;
                    3|ipv6|v6)   ip_mode="ipv6"; break ;;
                    *) warn "无效选项: ${ip_choice}，请输入 1（仅IPv4）、2（IPv4+IPv6双栈）或 3（IPv6优先）。" ;;
                esac
            done
        else
            [[ "$default_ip_choice" == "3" ]] && ip_mode="ipv6" || ip_mode="ipv4"
        fi
    fi

    case "$ip_mode" in
        ipv4) ok "已选择 IP 协议模式: 仅 IPv4 (ipv4)" ;;
        dual) ok "已选择 IP 协议模式: IPv4+IPv6 双栈 (dual)" ;;
        ipv6) ok "已选择 IP 协议模式: IPv6 优先接入 (ipv6)" ;;
        *)    die "无效的 --ip-mode 值: ${ip_mode}（可选: ipv4 | dual | ipv6）。" ;;
    esac

    local listen_bind=":${listen_port}"
    local tun_addr="10.9.0.1/24"
    local default_pub_host="${detected_v4}"
    case "$ip_mode" in
        ipv4)
            listen_bind="0.0.0.0:${listen_port}"
            tun_addr="10.9.0.1/24"
            default_pub_host="${detected_v4}"
            ;;
        dual)
            listen_bind=":${listen_port}"
            tun_addr="10.9.0.1/24,fd09::1/64"
            default_pub_host="${detected_v4:-$detected_v6}"
            ;;
        ipv6)
            listen_bind=":${listen_port}"
            tun_addr="10.9.0.1/24,fd09::1/64"
            default_pub_host="${detected_v6:-$detected_v4}"
            if [[ -z "$detected_v6" ]]; then
                warn "未检测到公网 IPv6，请确认服务器已配置 IPv6 或稍后使用 tsubasa ip 切换。"
            fi
            ;;
    esac

    # 6. 密码生成或自定义
    local password="${OPT_PASSWORD}"
    if [[ -z "$password" ]]; then
        local default_pw=""
        if [[ -f "$ENV_FILE" ]]; then
            default_pw="$(read_env_password)"
        fi
        if [[ -z "$default_pw" || "$default_pw" == "change-me-to-a-long-random-secret" ]]; then
            default_pw="$(gen_password)"
        fi
        password="$(prompt_input "设置连接密码 (留空使用强随机密码)" "$default_pw")"
    fi
    [[ ${#password} -ge 8 ]] || warn "密码长度较短，建议使用至少 16 位随机密码以抵抗离线猜测。"

    # 7. 可选端口带宽上限 (max-rate) 与连接窗口 (conn-window)
    local max_rate="${OPT_MAX_RATE}"
    if [[ -z "$max_rate" ]] && is_interactive; then
        max_rate="$(prompt_input "VPS 端口带宽上限（强烈建议限速 VPS 填标称带宽的 90%，如 180M / 450M，避免撞限速墙丢包；直接回车不限速）" "")"
    fi
    validate_rate_spec "$max_rate" || die "无效的 --max-rate 格式: ${max_rate}（示例: 180M / 500M / 1G）。"
    local conn_window="${OPT_CONN_WINDOW}"
    validate_size_spec "$conn_window" || die "无效的 --conn-window 格式: ${conn_window}（示例: 64M / 128M）。"

    # 8. 检测对外连接地址（用于生成 yamabiko 订阅链接）
    local pub_ip="${OPT_HOST}"
    if [[ -z "$pub_ip" ]]; then
        pub_ip="$(prompt_input "客户端连接本机的公网 IP 或域名（用于生成订阅链接）" "${default_pub_host}")"
    fi
    if [[ -n "$pub_ip" ]]; then
        validate_host_spec "$pub_ip" || die "无效的公网 IP 或域名格式: ${pub_ip}"
    fi

    # 9. 下载并安装官方最新版内核
    section "下载并安装 tsubasa v${target_ver}"
    download_and_install_release "$target_ver"

    # 10. 写入最佳配置文件
    section "生成最佳配置与安全凭证"
    mkdir -p "$CONFIG_DIR"
    chmod 755 "$CONFIG_DIR"

    # 写入受保护的环境变量文件（密码不进 TOML、不进 ps）
    cat >"$ENV_FILE" <<EOF
# /etc/tsubasa/tun.env (chmod 600, owned by root)
TSUBASA_PASSWORD=${password}
TSUBASA_FLAGS=-config ${CONFIG_FILE}
EOF
    chmod 600 "$ENV_FILE"

    # 写入 exit.toml
    {
        cat <<EOF
# /etc/tsubasa/exit.toml — 由 tsubasa_wiki 一键脚本自动生成 (最佳性能配置)
# 修改此文件后执行: systemctl reload tsubasa-tun (无感热重载，不断开现有连接)

mode      = "server"
listen    = "${listen_bind}"
transport = "auto"
tun-addr  = "${tun_addr}"
gateway   = true
streams   = true
fec       = true
multi     = true
firewall  = true
control   = "unix:${CONTROL_SOCK}"
EOF
        if [[ "$preset" == "quic" ]]; then
            if [[ -n "$look_site" ]]; then
                cat <<EOF

# QUIC / Chrome HTTP/3 伪装（主动探测者将透明回落至下方真实站点）
look      = "quic"
look-site = "${look_site}"
EOF
            else
                cat <<EOF

# QUIC / Chrome HTTP/3 伪装（v313.33+ 动态模式：自动跟随客户端多路径 SNI，留空 look-site）
look      = "quic"
EOF
            fi
        fi
        if [[ -n "$max_rate" ]]; then
            printf '\n# VPS 端口带宽保护上限（防撞母鸡硬限速 policer 丢包）\nmax-rate  = "%s"\n' "$max_rate"
        fi
        if [[ -n "$conn_window" ]]; then
            printf '\n# 单客户端 streams 总流控窗口上限（高 BDP 大内存线路专用）\nconn-window = "%s"\n' "$conn_window"
        fi
        if [[ "$OPT_C2C" -eq 1 ]]; then
            printf '\n# 允许客户端之间通过隧道内网互访\nclient-to-client = true\n'
        fi
        if [[ -f "$PEERS_FILE" ]]; then
            printf '\n# 多用户独立密码与 IP 隔离文件\npeers     = "%s"\n' "$PEERS_FILE"
        fi
    } >"$CONFIG_FILE"
    chmod 640 "$CONFIG_FILE"

    # 先安装本地管理快捷命令，确保 perf.conf 中的 ExecStartPre 可在首次启动即生效
    install_shortcut_script
    apply_ip_family_dropin "$ip_mode"
    apply_perf_dropin on
    save_meta "$pub_ip" "$preset" "$GH_PROXY" "$ip_mode"

    # 启动前使用官方内置 -check 严格自检配置
    info "正在使用 tsubasa-tun -check 验证配置..."
    if ! check_current_config; then
        die "配置验证未通过，请检查 ${CONFIG_FILE}。"
    fi
    ok "配置自检通过"

    # 11. 启动并设为开机自启
    section "启动 tsubasa-tun 服务"
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
    systemctl restart "$SERVICE_NAME"
    sleep 1.5

    if systemctl is-active --quiet "$SERVICE_NAME"; then
        ok "tsubasa-tun 服务已成功启动并设置为开机自启！"
    else
        err "tsubasa-tun 启动失败，最近日志如下:"
        journalctl -u "$SERVICE_NAME" -n 30 --no-pager >&2 || true
        exit 1
    fi

    # 12. 打印连接信息、订阅链接与防坑提示
    show_links "$pub_ip"
    print_post_install_tips "$listen_port" "$preset"
}

print_post_install_tips() {
    local port_spec="$1"
    local preset="$2"
    cat <<EOF

${C_BOLD}${C_YELLOW}================ 重要提示 ================${C_RESET}
1. ${C_BOLD}云厂商安全组 / 外部防火墙:${C_RESET}
   - ${C_BOLD}最小暴露面（推荐默认）:${C_RESET} 在云厂商控制台放行 ${C_GREEN}UDP ${port_spec}${C_RESET} 与 ${C_GREEN}TCP ${port_spec}${C_RESET} (transport=auto 同时支持 UDP 与 Fake-TCP)。
   - ${C_BOLD}进阶抗阻断（可选）:${C_RESET} 如确认本机 ${C_CYAN}10000-32767${C_RESET} 端口段无其他需隐藏的公网 UDP 服务，可额外放行 ${C_CYAN}UDP 10000-32767${C_RESET} 以激活 v313.33+ 空闲端口 1 秒逃逸与多端口自动扩容。
2. ${C_BOLD}推荐客户端:${C_RESET}
   - 官方客户端: ${C_CYAN}yamabiko (v313.43+)${C_RESET} (https://github.com/AFK-in-RL/yamabiko) — Windows/macOS/Linux，双端升至 v313.43+ 开启 0-RTT DNS 与高速 streams 模式
   - 社区原生客户端: ${C_CYAN}yamabiko-slugger${C_RESET} (https://github.com/theslugger/yamabiko-slugger) — 更新及时、轻量原生，覆盖 macOS / iOS / Android / Windows
3. ${C_BOLD}日常运维快捷命令:${C_RESET}
   - 打开管理菜单: ${C_GREEN}tsubasa${C_RESET}
   - 切换部署模式: ${C_GREEN}tsubasa mode${C_RESET}     (QUIC 伪装 ↔ 多端口跳跃，免重装)
   - 切换 IP 协议: ${C_GREEN}tsubasa ip${C_RESET}       (仅 IPv4 / 双栈 / IPv6 优先，免重装)
   - 网络一键调优: ${C_GREEN}tsubasa tune${C_RESET}     (BBR / 64MB 缓冲 / TCP / 转发优化)
   - 一键升级内核: ${C_GREEN}tsubasa upgrade${C_RESET}  (自动校验 + 无感热重载)
   - 查看订阅链接: ${C_GREEN}tsubasa link${C_RESET}
   - 查看运行状态: ${C_GREEN}tsubasa status${C_RESET}
   - 一键彻底卸载: ${C_GREEN}tsubasa uninstall${C_RESET}
${C_BOLD}${C_YELLOW}==========================================${C_RESET}
EOF
}

# ------------------------------------------------------------------------------
# 一键升级到最新内核（严格校验 + -check 预检 + 失败自动回滚 + SIGHUP 无感热重载）
# ------------------------------------------------------------------------------
do_upgrade() {
    require_root
    require_linux_systemd
    load_meta

    section "tsubasa 一键升级至最新内核"
    local current_ver
    current_ver="$(get_installed_version)"
    if [[ -z "$current_ver" ]]; then
        die "未检测到已安装的 tsubasa-tun，请先运行安装命令（tsubasa install）。"
    fi
    info "当前已安装内核版本: v${current_ver}"

    local target_ver="${OPT_VERSION#v}"
    if [[ -z "$target_ver" ]]; then
        info "正在检查 ${UPSTREAM_REPO} 最新官方版本..."
        target_ver="$(get_latest_version)"
    fi
    info "目标官方内核版本:   v${target_ver}"

    if [[ "$current_ver" == "$target_ver" ]]; then
        ok "当前已经是最新内核 v${current_ver}，无需升级！"
        return 0
    fi

    local backup_dir
    backup_dir="$(mktemp -d)"
    CLEANUP_PATHS+=("$backup_dir")

    download_and_install_release "$target_ver" "$backup_dir"

    # 若存在配置文件，在热重载前用新内核执行 -check 验证兼容性
    if [[ -f "$CONFIG_FILE" && -f "$ENV_FILE" ]]; then
        info "正在验证新内核与现有配置的兼容性 (-check)..."
        if ! check_current_config; then
            err "新内核配置验证失败！正在自动回滚至 v${current_ver}..."
            for bin in "${BINARIES[@]}"; do
                if [[ -f "${backup_dir}/${bin}" ]]; then
                    install -m 755 "${backup_dir}/${bin}" "${INSTALL_BIN_DIR}/${bin}.rollback"
                    mv -f "${INSTALL_BIN_DIR}/${bin}.rollback" "${INSTALL_BIN_DIR}/${bin}"
                fi
            done
            die "已安全回滚至 v${current_ver}，正在运行的服务未受影响。"
        fi
        ok "新内核配置验证通过！"
    fi

    # 对运行中的服务执行无感热重载 (SIGHUP)，保持客户端现有 TCP 流不断线
    if systemctl is-active --quiet "$SERVICE_NAME"; then
        info "正在执行无感热重载 (systemctl reload ${SERVICE_NAME})，现有连接将平滑接管..."
        if systemctl reload "$SERVICE_NAME" 2>/dev/null; then
            sleep 2
            if systemctl is-active --quiet "$SERVICE_NAME"; then
                ok "无感热重载完成！tsubasa 已平滑升级: v${current_ver} -> v${target_ver}"
            else
                warn "热重载后服务未处于活动状态，尝试常规重启..."
                systemctl restart "$SERVICE_NAME"
                sleep 1.5
                systemctl is-active --quiet "$SERVICE_NAME" \
                    && ok "服务已重启并升级至 v${target_ver}" \
                    || die "升级后服务启动失败，请执行 journalctl -u ${SERVICE_NAME} -n 50 查看原因。"
            fi
        else
            warn "systemctl reload 不可用，执行常规重启..."
            systemctl restart "$SERVICE_NAME"
            sleep 1.5
            systemctl is-active --quiet "$SERVICE_NAME" \
                && ok "服务已重启并升级至 v${target_ver}" \
                || die "升级后服务启动失败，请检查日志。"
        fi
    else
        ok "二进制已升级至 v${target_ver}（${SERVICE_NAME} 当前未运行）。"
    fi

    # 显示升级后版本与硬件加速详情
    info "当前版本信息: $("${INSTALL_BIN_DIR}/tsubasa-tun" -version 2>/dev/null || true)"
}

# ------------------------------------------------------------------------------
# 一键彻底卸载
# ------------------------------------------------------------------------------
do_uninstall() {
    require_root

    section "tsubasa 一键卸载"
    if ! prompt_confirm "确定要停止并彻底卸载 tsubasa 吗？" "N"; then
        info "已取消卸载。"
        return 0
    fi

    # 1. 优雅停止所有 tsubasa systemd 服务（SIGTERM 让程序自动还原 NAT/路由/防火墙）
    for svc in tsubasa-tun tsubasa-server tsubasa-middle; do
        if has_cmd systemctl; then
            if systemctl is-active --quiet "$svc" 2>/dev/null; then
                info "正在优雅停止 ${svc}（等待自动清理 TUN、NAT 与防火墙规则）..."
                systemctl stop "$svc" 2>/dev/null || true
            fi
            if systemctl is-enabled --quiet "$svc" 2>/dev/null; then
                systemctl disable "$svc" 2>/dev/null || true
            fi
        fi
        rm -f "/etc/systemd/system/${svc}.service"
        rm -rf "/etc/systemd/system/${svc}.service.d"
    done

    if has_cmd systemctl && [[ -d /run/systemd/system ]]; then
        systemctl daemon-reload 2>/dev/null || true
        systemctl reset-failed 2>/dev/null || true
    fi

    # 2. 删除所有二进制与快捷命令
    for bin in "${BINARIES[@]}"; do
        rm -f "${INSTALL_BIN_DIR}/${bin}" "${INSTALL_BIN_DIR}/${bin}.new"
    done
    rm -f "$SHORTCUT_BIN" "${SHORTCUT_BIN}.new" "$CONTROL_SOCK"
    ok "已移除 tsubasa 内核程序、systemd 服务与快捷命令"

    # 3. 清理内核优化配置
    if [[ -f "$SYSCTL_FILE" ]]; then
        rm -f "$SYSCTL_FILE"
        sysctl --system >/dev/null 2>&1 || true
        ok "已移除内核优化配置 (${SYSCTL_FILE})"
    fi

    # 4. 清理配置目录
    if [[ "$KEEP_CONFIG" -eq 1 ]]; then
        info "已按 --keep-config 保留配置目录: ${CONFIG_DIR}"
    else
        if [[ -d "$CONFIG_DIR" ]]; then
            rm -rf "$CONFIG_DIR"
            ok "已删除配置目录: ${CONFIG_DIR}"
        fi
    fi

    ok "tsubasa 已彻底卸载完成！"
}

# ------------------------------------------------------------------------------
# 导出 yamabiko 订阅链接与客户端配置片段
# ------------------------------------------------------------------------------
show_links() {
    local host="${1:-${OPT_HOST}}"
    load_meta
    [[ -z "$host" ]] && host="${SERVER_HOST:-}"
    [[ -z "$host" ]] && host="$(detect_public_ipv4)"
    [[ -z "$host" ]] && host="YOUR_SERVER_IP"

    [[ -x "${INSTALL_BIN_DIR}/tsubasa-tun" && -f "$CONFIG_FILE" && -f "$ENV_FILE" ]] \
        || die "未找到完整的安装配置（${CONFIG_FILE} / ${ENV_FILE}）。"

    section "yamabiko 客户端订阅链接 (tsubasa://)"
    local pw links=""
    pw="$(read_env_password)"
    links="$(TSUBASA_PASSWORD="$pw" "${INSTALL_BIN_DIR}/tsubasa-tun" -config "$CONFIG_FILE" -link "$host" 2>&1)" \
        || die "生成订阅链接失败: ${links}"

    printf "${C_GREEN}%s${C_RESET}\n" "$links"

    # 同时输出可读的 yamabiko.toml 参考配置（适合无界面 Linux / 命令行客户端）
    local listen_val port_first look_val look_site_val sni_host tun_val
    listen_val="$(sed -n 's/^[[:space:]]*listen[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"
    port_first="${listen_val##*:}"
    port_first="${port_first%%-*}"
    [[ -z "$port_first" ]] && port_first="443"
    look_val="$(sed -n 's/^[[:space:]]*look[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"
    look_site_val="$(sed -n 's/^[[:space:]]*look-site[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"
    sni_host="${look_site_val%%:*}"
    tun_val="$(sed -n 's/^[[:space:]]*tun-addr[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"

    local client_tun="10.9.0.2/24"
    local v6_route=""
    if [[ "$tun_val" == *fd09::* ]]; then
        client_tun="10.9.0.2/24,fd09::2/64"
        v6_route=$'\n[route]\nipv6 = "tunnel"'
    fi

    section "yamabiko.toml 参考配置（可选，桌面端直接粘贴上方链接即可）"
    local exit_addr
    exit_addr="$(join_host_port "$host" "$port_first")"
    cat <<EOF
password  = "${pw}"
exits     = ["vps=${exit_addr}"]
tun-addr  = "${client_tun}"
transport = "faketcp-auto"
paths     = 4
EOF
    if [[ "$look_val" == "quic" ]]; then
        printf 'look      = "quic"\n'
        if [[ -n "$sni_host" ]]; then
            printf 'look-name = "%s"\n' "$sni_host"
        fi
    else
        cat <<'EOF'

[obfs]
enabled = true
EOF
    fi
    cat <<EOF

[fec]
enabled = true${v6_route}
EOF

    # 双栈模式下，如存在另一协议的公网地址，附带提示以便多路径并发或自由切换
    local cur_ip_mode
    cur_ip_mode="$(get_current_ip_mode)"
    if [[ "$cur_ip_mode" == "dual" || "$cur_ip_mode" == "ipv6" ]]; then
        local alt_v6 alt_v4
        if [[ "$host" != *:* ]]; then
            alt_v6="$(detect_public_ipv6)"
            if [[ -n "$alt_v6" ]]; then
                local v6_links=""
                v6_links="$(TSUBASA_PASSWORD="$pw" "${INSTALL_BIN_DIR}/tsubasa-tun" -config "$CONFIG_FILE" -link "$alt_v6" 2>/dev/null || true)"
                if [[ -n "$v6_links" ]]; then
                    printf "\n${C_DIM}# 附：公网 IPv6 直连订阅链接（可选，或在上方链接后追加 &also=[%s]:%s 启用双栈并发）:${C_RESET}\n" "$alt_v6" "$port_first"
                    printf "${C_CYAN}%s${C_RESET}\n" "$v6_links"
                fi
            fi
        else
            alt_v4="$(detect_public_ipv4)"
            if [[ -n "$alt_v4" ]]; then
                local v4_links=""
                v4_links="$(TSUBASA_PASSWORD="$pw" "${INSTALL_BIN_DIR}/tsubasa-tun" -config "$CONFIG_FILE" -link "$alt_v4" 2>/dev/null || true)"
                if [[ -n "$v4_links" ]]; then
                    printf "\n${C_DIM}# 附：公网 IPv4 备用订阅链接:${C_RESET}\n"
                    printf "${C_CYAN}%s${C_RESET}\n" "$v4_links"
                fi
            fi
        fi
    fi
}

# ------------------------------------------------------------------------------
# 切换 IP 协议模式（无需重装，支持 ipv4 / dual / ipv6 一键切换）
# ------------------------------------------------------------------------------
switch_ip_mode() {
    require_root
    require_linux_systemd
    [[ -f "$CONFIG_FILE" && -f "$ENV_FILE" ]] || die "未找到 ${CONFIG_FILE}，请先安装 tsubasa。"
    load_meta

    local cur_mode
    cur_mode="$(get_current_ip_mode)"
    info "正在检测本机公网 IPv4 / IPv6 地址..."
    local detected_v4 detected_v6
    detected_v4="$(detect_public_ipv4)"
    detected_v6="$(detect_public_ipv6)"

    local new_mode="${1:-${OPT_IP_MODE}}"
    if [[ -z "$new_mode" ]]; then
        is_interactive || die "非交互模式下请直接指定模式: tsubasa ip <ipv4|dual|ipv6>"
        section "切换 IP 协议模式（当前: ${cur_mode}）"
        {
            printf "本机公网检测: IPv4=${C_CYAN}%s${C_RESET} | IPv6=${C_CYAN}%s${C_RESET}\n\n" "${detected_v4:-无}" "${detected_v6:-无}"
            printf "  ${C_GREEN}1)${C_RESET} ${C_BOLD}仅 IPv4${C_RESET}       [ipv4] — 强制接入与 streams 出站全部走 IPv4，避免 IPv6 风控/送中（不影响宿主机 IPv6）\n"
            printf "  ${C_CYAN}2)${C_RESET} ${C_BOLD}IPv4+IPv6双栈${C_RESET} [dual] — 同时支持 v4/v6 接入与隧道双栈（双栈 VPS 访问外部双栈网站默认优先走 IPv6）\n"
            printf "  ${C_CYAN}3)${C_RESET} ${C_BOLD}IPv6 优先接入${C_RESET} [ipv6] — 生成公网 IPv6 订阅链接供客户端直连，同时开启隧道双栈出站\n"
            printf "  ${C_DIM}0)${C_RESET} 取消返回\n\n"
        } >/dev/tty
        local sel
        while true; do
            sel="$(prompt_input "请选择目标 IP 模式 (1=仅IPv4 / 2=IPv4+IPv6双栈 / 3=IPv6优先 / 0=取消)" "1")"
            case "$sel" in
                1|ipv4|v4) new_mode="ipv4"; break ;;
                2|dual)    new_mode="dual"; break ;;
                3|ipv6|v6) new_mode="ipv6"; break ;;
                0|"")      info "已取消切换。"; return 0 ;;
                *)         warn "无效选项: ${sel}，请输入 1（仅IPv4）、2（IPv4+IPv6双栈）、3（IPv6优先）或 0（取消）。" ;;
            esac
        done
    fi

    case "$new_mode" in
        ipv4|dual|ipv6) ;;
        *) die "无效的 IP 协议模式: ${new_mode}（可选: ipv4 | dual | ipv6）。" ;;
    esac

    # 提取当前配置的端口/端口段（兼容 :443 / 0.0.0.0:443 / [::]:443 / :15300-15307）
    local cur_listen port_part
    cur_listen="$(sed -n 's/^[[:space:]]*listen[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"
    port_part="${cur_listen##*:}"
    [[ -z "$port_part" ]] && port_part="443"

    local new_listen=":${port_part}"
    local new_tun="10.9.0.1/24"
    local new_host="${SERVER_HOST:-}"
    case "$new_mode" in
        ipv4)
            new_listen="0.0.0.0:${port_part}"
            new_tun="10.9.0.1/24"
            if [[ -z "$new_host" || "$new_host" == *:* ]]; then
                new_host="${detected_v4}"
            fi
            ;;
        dual)
            new_listen=":${port_part}"
            new_tun="10.9.0.1/24,fd09::1/64"
            if [[ -z "$new_host" ]]; then
                new_host="${detected_v4:-$detected_v6}"
            fi
            ;;
        ipv6)
            new_listen=":${port_part}"
            new_tun="10.9.0.1/24,fd09::1/64"
            if [[ -n "$detected_v6" && ( -z "$new_host" || "$new_host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ) ]]; then
                new_host="${detected_v6}"
            fi
            ;;
    esac

    # 备份并原子更新 exit.toml 中的 listen 与 tun-addr
    local tmp_cfg
    tmp_cfg="$(mktemp "${CONFIG_DIR}/.exit.XXXXXX")"
    awk -v l="$new_listen" -v t="$new_tun" '
        /^[[:space:]]*listen[[:space:]]*=/   { print "listen    = \"" l "\""; next }
        /^[[:space:]]*tun-addr[[:space:]]*=/ { print "tun-addr  = \"" t "\""; next }
        { print }
    ' "$CONFIG_FILE" >"$tmp_cfg"
    chmod 640 "$tmp_cfg"
    mv -f "$tmp_cfg" "$CONFIG_FILE"

    # 若切回纯 IPv4 且存在 peers.toml 中的 fd09:: 地址，自动清理以免冲突
    if [[ "$new_mode" == "ipv4" && -f "$PEERS_FILE" ]] && grep -q 'fd09::' "$PEERS_FILE"; then
        cp -a "$PEERS_FILE" "${PEERS_FILE}.bak"
        sed -i -E 's/,[[:space:]]*"fd09::[^"]*"//g' "$PEERS_FILE"
        info "已同步移除 ${PEERS_FILE} 中的 IPv6 地址（旧文件已备份为 ${PEERS_FILE}.bak）"
    fi

    apply_ip_family_dropin "$new_mode"
    save_meta "$new_host" "$(get_current_preset_mode)" "$GH_PROXY" "$new_mode"

    info "正在验证新配置..."
    check_current_config || die "配置自检失败，请检查 ${CONFIG_FILE}。"

    info "正在重启 ${SERVICE_NAME} 以应用新的 IP 协议模式..."
    systemctl restart "$SERVICE_NAME"
    sleep 1.5
    if systemctl is-active --quiet "$SERVICE_NAME"; then
        ok "IP 协议模式已切换为: ${new_mode}"
        show_links "$new_host"
    else
        err "服务重启失败，最近日志如下:"
        journalctl -u "$SERVICE_NAME" -n 30 --no-pager >&2 || true
        exit 1
    fi
}

# ------------------------------------------------------------------------------
# 切换部署预设模式（无需重装，支持 quic / multiport 一键切换，保留密码/IP模式/peers）
# ------------------------------------------------------------------------------
switch_preset_mode() {
    require_root
    require_linux_systemd
    [[ -f "$CONFIG_FILE" && -f "$ENV_FILE" ]] || die "未找到 ${CONFIG_FILE}，请先安装 tsubasa。"
    load_meta

    local cur_preset cur_ip_mode cur_listen cur_port cur_sni
    cur_preset="$(get_current_preset_mode)"
    cur_ip_mode="$(get_current_ip_mode)"
    cur_listen="$(sed -n 's/^[[:space:]]*listen[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"
    cur_port="${cur_listen##*:}"
    cur_sni="$(sed -n 's/^[[:space:]]*look-site[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"

    local cur_preset_label="QUIC 伪装 (quic)"
    [[ "$cur_preset" == "multiport" ]] && cur_preset_label="多端口跳跃 (multiport)"

    local new_preset="${1:-${OPT_MODE}}"
    if [[ -z "$new_preset" ]]; then
        is_interactive || die "非交互模式下请直接指定模式: tsubasa mode <quic|multiport>"
        local default_sel="2"
        [[ "$cur_preset" == "multiport" ]] && default_sel="1"

        section "切换部署预设模式（当前: ${cur_preset_label} | 监听: ${cur_listen:-未知}）"
        {
            printf "  ${C_GREEN}1)${C_RESET} ${C_BOLD}QUIC/Chrome HTTP/3 深度伪装模式${C_RESET} [quic]      — 单端口(推荐 443) + 主动探测回落真实站点\n"
            printf "  ${C_CYAN}2)${C_RESET} ${C_BOLD}多端口跳跃抗丢包增强模式${C_RESET}        [multiport] — 端口段(推荐 15300-15307) + 加密混淆，避免单端口限速/封锁\n"
            printf "  ${C_DIM}0)${C_RESET} 取消返回\n\n"
        } >/dev/tty
        local sel
        while true; do
            sel="$(prompt_input "请选择目标部署模式 (1=QUIC伪装 / 2=多端口跳跃 / 0=取消)" "$default_sel")"
            case "$sel" in
                1|quic)      new_preset="quic"; break ;;
                2|multiport) new_preset="multiport"; break ;;
                0|"")        info "已取消切换。"; return 0 ;;
                *)           warn "无效选项: ${sel}，请输入 1（QUIC伪装）、2（多端口跳跃）或 0（取消）。" ;;
            esac
        done
    fi

    case "$new_preset" in
        quic|multiport) ;;
        *) die "无效的部署模式: ${new_preset}（可选: quic | multiport）。" ;;
    esac

    # 确定目标监听端口
    local listen_port="${OPT_PORT#:}"
    if [[ -z "$listen_port" ]]; then
        if [[ "$new_preset" == "quic" ]]; then
            local port443_other_busy=0
            if [[ "$cur_port" != "443" ]] && is_port_in_use 443; then
                port443_other_busy=1
            fi
            if [[ "$port443_other_busy" -eq 1 ]]; then
                if is_interactive; then
                    listen_port="$(prompt_input "443 端口已被其他程序占用，请输入空闲端口（如 8443）" "8443")"
                else
                    listen_port="8443"
                fi
            else
                if is_interactive; then
                    listen_port="$(prompt_input "QUIC 伪装监听端口（强烈推荐 443）" "443")"
                else
                    listen_port="443"
                fi
            fi
        else
            local default_mp_port="15300-15307"
            [[ "$cur_port" == *-* ]] && default_mp_port="$cur_port"
            if is_interactive; then
                listen_port="$(prompt_input "多端口监听端口或端口段（最多 64 个端口，推荐 15300-15307）" "$default_mp_port")"
            else
                listen_port="$default_mp_port"
            fi
        fi
    fi
    listen_port="${listen_port#:}"
    validate_port_spec "$listen_port" || die "无效的端口或端口段: ${listen_port}（单端口 1-65535，或端口段如 15300-15307 且不超过 64 个端口）。"

    # 若目标为 quic，确定回落策略（留空为 v313.33+ 动态多站点自动适配）
    local look_site="${OPT_SNI}"
    if [[ "$new_preset" == "quic" ]]; then
        if [[ -z "$look_site" ]]; then
            if is_interactive; then
                {
                    printf "\n${C_BOLD}请选择 QUIC/TLS 伪装回落策略${C_RESET}（v313.33+ 留空可自动适配多路径动态 SNI）:\n"
                    printf "  ${C_GREEN}1)${C_RESET} ${C_BOLD}动态多站点自动适配${C_RESET} (推荐，留空 look-site：自动跟随客户端 16 个 HTTP/3 站点与 1 秒阻断逃逸)\n"
                    printf "  ${C_CYAN}2)${C_RESET} www.fastly.com:443        (固定回落站点，全球 CDN 低延迟)\n"
                    printf "  ${C_CYAN}3)${C_RESET} developer.mozilla.org:443\n"
                    printf "  ${C_CYAN}4)${C_RESET} www.shopify.com:443\n"
                    printf "  ${C_CYAN}5)${C_RESET} caddyserver.com:443\n"
                    printf "  或直接输入自定义域名（如 example.com 或 example.com:443）\n\n"
                } >/dev/tty
                local sni_in
                sni_in="$(prompt_input "请选择策略编号 (1=动态自动适配 / 2=fastly / 3=mozilla / 4=shopify / 5=caddy) 或输入域名" "1")"
                case "$sni_in" in
                    1|""|auto|none) look_site="" ;;
                    2)              look_site="www.fastly.com:443" ;;
                    3)              look_site="developer.mozilla.org:443" ;;
                    4)              look_site="www.shopify.com:443" ;;
                    5)              look_site="caddyserver.com:443" ;;
                    *)              look_site="$sni_in" ;;
                esac
            else
                look_site="${cur_sni:-}"
            fi
        elif [[ "$look_site" == "auto" || "$look_site" == "none" ]]; then
            look_site=""
        fi
        if [[ -n "$look_site" ]]; then
            if [[ "$look_site" != *:* ]]; then
                look_site="${look_site}:443"
            fi
            validate_host_spec "$look_site" || die "无效的回落站点格式: ${look_site}"
        fi
    fi

    # 保持当前 IP 协议模式的绑定地址前缀
    local new_listen=":${listen_port}"
    [[ "$cur_ip_mode" == "ipv4" ]] && new_listen="0.0.0.0:${listen_port}"

    # 在临时文件中生成新配置，先通过 -check 验证再原子替换，避免写入损坏配置
    local tmp_cfg
    tmp_cfg="$(mktemp "${CONFIG_DIR}/.exit.XXXXXX")"
    CLEANUP_PATHS+=("$tmp_cfg")

    awk -v l="$new_listen" '
        /^[[:space:]]*listen[[:space:]]*=/    { print "listen    = \"" l "\""; next }
        /^[[:space:]]*look[[:space:]]*=/      { next }
        /^[[:space:]]*look-site[[:space:]]*=/ { next }
        /^[[:space:]]*obfs[[:space:]]*=/      { next }
        /^[[:space:]]*#[[:space:]]*QUIC \/ Chrome HTTP\/3 伪装/ { next }
        { print }
    ' "$CONFIG_FILE" | awk '
        NF { blank=0; print; next }
        !blank { blank=1; print }
    ' >"$tmp_cfg"

    if [[ "$new_preset" == "quic" ]]; then
        if [[ -n "$look_site" ]]; then
            cat >>"$tmp_cfg" <<EOF

# QUIC / Chrome HTTP/3 伪装（主动探测者将透明回落至下方真实站点）
look      = "quic"
look-site = "${look_site}"
EOF
        else
            cat >>"$tmp_cfg" <<EOF

# QUIC / Chrome HTTP/3 伪装（v313.33+ 动态模式：自动跟随客户端多路径 SNI，留空 look-site）
look      = "quic"
EOF
        fi
    fi
    chmod 640 "$tmp_cfg"

    info "正在使用 tsubasa-tun -check 验证新配置..."
    check_current_config "$tmp_cfg" || die "新配置自检失败，已保持原配置不变。"
    mv -f "$tmp_cfg" "$CONFIG_FILE"

    save_meta "${SERVER_HOST:-}" "$new_preset" "$GH_PROXY" "$cur_ip_mode"

    info "正在重启 ${SERVICE_NAME} 以应用新的部署模式..."
    systemctl restart "$SERVICE_NAME"
    sleep 1.5
    if systemctl is-active --quiet "$SERVICE_NAME"; then
        if [[ "$new_preset" == "quic" ]]; then
            ok "部署模式已切换为: QUIC 伪装 (listen=${new_listen}, look-site=${look_site:-动态自动适配})"
        else
            ok "部署模式已切换为: 多端口跳跃 (listen=${new_listen})"
        fi
        show_links "${SERVER_HOST:-}"
        printf "\n${C_YELLOW}[提醒]${C_RESET} 请确认云厂商安全组已放行新端口: ${C_GREEN}UDP ${listen_port}${C_RESET} 与 ${C_GREEN}TCP ${listen_port}${C_RESET}，并在客户端重新导入上方链接。\n"
    else
        err "服务重启失败，最近日志如下:"
        journalctl -u "$SERVICE_NAME" -n 30 --no-pager >&2 || true
        exit 1
    fi
}

# ------------------------------------------------------------------------------
# 查看服务状态、硬件加速与实时控制接口统计
# ------------------------------------------------------------------------------
show_status() {
    section "tsubasa 运行状态与环境体检"
    local ver_line="未安装"
    if [[ -x "${INSTALL_BIN_DIR}/tsubasa-tun" ]]; then
        ver_line="$("${INSTALL_BIN_DIR}/tsubasa-tun" -version 2>/dev/null || echo "未知")"
    fi
    printf "  内核版本:   ${C_CYAN}%s${C_RESET}\n" "$ver_line"

    if has_cmd systemctl && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        printf "  服务状态:   ${C_GREEN}运行中 (active)${C_RESET}\n"
    else
        printf "  服务状态:   ${C_RED}未运行${C_RESET}\n"
    fi

    local preset_cur preset_desc
    preset_cur="$(get_current_preset_mode)"
    case "$preset_cur" in
        quic)      preset_desc="QUIC/Chrome HTTP/3 伪装模式 (quic)" ;;
        multiport) preset_desc="多端口跳跃抗丢包模式 (multiport)" ;;
        *)         preset_desc="$preset_cur" ;;
    esac
    printf "  部署模式:   ${C_CYAN}%s${C_RESET}\n" "$preset_desc"

    local ip_mode_cur ip_mode_desc
    ip_mode_cur="$(get_current_ip_mode)"
    case "$ip_mode_cur" in
        ipv4) ip_mode_desc="仅 IPv4（已屏蔽 tsubasa-tun 的 IPv6 套接字，强制全走 IPv4）" ;;
        dual) ip_mode_desc="IPv4 + IPv6 双栈（访问双栈网站默认优先 IPv6）" ;;
        ipv6) ip_mode_desc="IPv6 优先接入 + 双栈隧道" ;;
        *)    ip_mode_desc="$ip_mode_cur" ;;
    esac
    printf "  IP 协议:    ${C_CYAN}%s${C_RESET}\n" "$ip_mode_desc"

    if [[ -r /proc/sys/net/core/rmem_max ]]; then
        local rmem rmem_mb cc qdisc fwd
        rmem="$(read_sysctl_val net.core.rmem_max)"
        if [[ "$rmem" =~ ^[0-9]+$ ]]; then
            rmem_mb="$(( rmem / 1048576 ))MB"
        else
            rmem_mb="N/A"
        fi
        cc="$(read_sysctl_val net.ipv4.tcp_congestion_control)"
        qdisc="$(read_sysctl_val net.core.default_qdisc)"
        fwd="$(read_sysctl_val net.ipv4.ip_forward)"
        printf "  内核调优:   rmem_max=%s (%s) | qdisc=%s | cc=%s | ip_forward=%s\n" \
            "$rmem" "$rmem_mb" "$qdisc" "$cc" "$fwd"
    fi

    if [[ -f "$CONFIG_FILE" ]]; then
        printf "  配置文件:   %s\n" "$CONFIG_FILE"
        grep -E '^[[:space:]]*(listen|transport|tun-addr|streams|fec|gateway|look|look-site|max-rate|peers)[[:space:]]*=' "$CONFIG_FILE" \
            | sed 's/^/    /' || true
    fi

    if [[ -S "$CONTROL_SOCK" ]] && has_cmd curl; then
        section "实时控制接口统计 (${CONTROL_SOCK})"
        local about users
        about="$(curl -fsS --unix-socket "$CONTROL_SOCK" "http://localhost/v1/about" 2>/dev/null || true)"
        users="$(curl -fsS --unix-socket "$CONTROL_SOCK" "http://localhost/v1/users" 2>/dev/null || true)"
        [[ -n "$about" ]] && printf "  关于: %s\n" "$about"
        [[ -n "$users" ]] && printf "  用户: %s\n" "$users"
    fi
}

# ------------------------------------------------------------------------------
# 多用户 peers.toml 管理（热重载生效）
# ------------------------------------------------------------------------------
manage_peers() {
    require_root
    [[ -f "$CONFIG_FILE" ]] || die "未找到 ${CONFIG_FILE}，请先安装 tsubasa。"

    while true; do
        section "多用户管理 (${PEERS_FILE})"
        if [[ -f "$PEERS_FILE" ]]; then
            info "当前已配置用户:"
            grep -E '^\[|^ips[[:space:]]*=' "$PEERS_FILE" | sed 's/^/  /' || echo "  (空)"
        else
            info "当前使用共享密码模式（尚未启用 peers.toml 独立用户隔离）。"
        fi
        printf "\n  1) 添加新用户（自动分配独立密码与内网 IP 并热重载）\n"
        printf "  2) 删除指定用户（并热重载立即踢下线）\n"
        printf "  3) 查看所有用户订阅链接 (tsubasa://)\n"
        printf "  0) 返回\n\n"

        local choice
        choice="$(prompt_input "请选择操作" "0")"
        case "$choice" in
            1)
                local uname
                uname="$(prompt_input "输入用户名（仅字母、数字、横线，如 laptop / phone）" "")"
                [[ "$uname" =~ ^[A-Za-z0-9_-]+$ ]] || { warn "用户名格式无效。"; continue; }
                if [[ -f "$PEERS_FILE" ]] && grep -q "^\[${uname}\]$" "$PEERS_FILE"; then
                    warn "用户 ${uname} 已存在。"
                    continue
                fi

                # 自动寻找下一个空闲的 10.9.0.X (从 .2 开始)
                local next_octet=2
                if [[ -f "$PEERS_FILE" ]]; then
                    while grep -q "10\.9\.0\.${next_octet}\b" "$PEERS_FILE"; do
                        next_octet=$((next_octet + 1))
                    done
                fi
                (( next_octet <= 254 )) || { warn "内网 IP 段已满。"; continue; }

                local u_pw
                u_pw="$(gen_password)"
                local tun_val
                tun_val="$(sed -n 's/^[[:space:]]*tun-addr[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | head -n 1)"
                local ips_str="[\"10.9.0.${next_octet}\"]"
                if [[ "$tun_val" == *fd09::* ]]; then
                    ips_str="[\"10.9.0.${next_octet}\", \"fd09::${next_octet}\"]"
                fi

                local tmp_peers
                tmp_peers="$(mktemp "${CONFIG_DIR}/.peers.XXXXXX")"
                [[ -f "$PEERS_FILE" ]] && cp -a "$PEERS_FILE" "$tmp_peers"
                cat >>"$tmp_peers" <<EOF

[${uname}]
password = "${u_pw}"
ips = ${ips_str}
EOF
                chmod 600 "$tmp_peers"
                mv -f "$tmp_peers" "$PEERS_FILE"

                # 确保 exit.toml 已启用 peers 指向
                if ! grep -Eq '^[[:space:]]*peers[[:space:]]*=' "$CONFIG_FILE"; then
                    printf '\npeers     = "%s"\n' "$PEERS_FILE" >>"$CONFIG_FILE"
                fi

                if check_current_config; then
                    systemctl reload "$SERVICE_NAME" 2>/dev/null || systemctl restart "$SERVICE_NAME"
                    ok "用户 [${uname}] 已添加 (${ips_str}) 并热重载生效！"
                    show_links
                else
                    err "配置校验失败，请检查 ${PEERS_FILE}。"
                fi
                ;;
            2)
                [[ -f "$PEERS_FILE" ]] || { warn "尚无 peers.toml 文件。"; continue; }
                local del_name
                del_name="$(prompt_input "输入要删除的用户名" "")"
                [[ -n "$del_name" ]] || continue
                if ! grep -q "^\[${del_name}\]$" "$PEERS_FILE"; then
                    warn "未找到用户 [${del_name}]。"
                    continue
                fi
                local tmp_peers
                tmp_peers="$(mktemp "${CONFIG_DIR}/.peers.XXXXXX")"
                awk -v target="[${del_name}]" '
                    /^\[/ { skip = ($0 == target) }
                    !skip { print }
                ' "$PEERS_FILE" >"$tmp_peers"
                chmod 600 "$tmp_peers"
                mv -f "$tmp_peers" "$PEERS_FILE"
                systemctl reload "$SERVICE_NAME" 2>/dev/null || systemctl restart "$SERVICE_NAME"
                ok "用户 [${del_name}] 已移除并热重载生效。"
                ;;
            3)
                show_links
                ;;
            0|"")
                break
                ;;
        esac
    done
}

# ------------------------------------------------------------------------------
# 更新脚本自身
# ------------------------------------------------------------------------------
do_self_update() {
    require_root
    load_meta
    section "更新 tsubasa 管理脚本"
    curl -fsSL --connect-timeout 10 --max-time 30 "$(gh_url "$WIKI_RAW_URL")" -o "${SHORTCUT_BIN}.new" \
        || die "下载最新脚本失败，请检查网络或设置 --mirror。"
    chmod 755 "${SHORTCUT_BIN}.new"
    mv -f "${SHORTCUT_BIN}.new" "$SHORTCUT_BIN"
    ok "脚本已更新到最新版本 (${SHORTCUT_BIN})。"
}

# ------------------------------------------------------------------------------
# 交互式主菜单
# ------------------------------------------------------------------------------
show_menu() {
    require_root
    load_meta

    while true; do
        local cur_ver svc_status
        cur_ver="$(get_installed_version)"
        [[ -z "$cur_ver" ]] && cur_ver="未安装" || cur_ver="v${cur_ver}"
        if has_cmd systemctl && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            svc_status="${C_GREEN}运行中${C_RESET}"
        else
            svc_status="${C_RED}未运行${C_RESET}"
        fi

        printf "\n${C_BOLD}${C_BLUE}====================================================${C_RESET}\n"
        printf "${C_BOLD}   tsubasa 一键安装与运维管理面板  ${C_DIM}(v%s)${C_RESET}\n" "$SCRIPT_VERSION"
        printf "   原项目: https://github.com/%s\n" "$UPSTREAM_REPO"
        printf "   当前内核: ${C_CYAN}%s${C_RESET}   |   服务状态: %b\n" "$cur_ver" "$svc_status"
        printf "${C_BOLD}${C_BLUE}====================================================${C_RESET}\n"
        printf "  ${C_GREEN}1.${C_RESET} 一键安装 / 重新配置 tsubasa (最佳性能预设)\n"
        printf "  ${C_GREEN}2.${C_RESET} 一键升级到最新官方内核 (无感热重载不断线)\n"
        printf "  ${C_RED}3.${C_RESET} 一键彻底卸载 tsubasa\n"
        printf "  --------------------------------------------------\n"
        printf "  ${C_CYAN}4.${C_RESET} 查看运行状态、硬件加速与在线用户统计\n"
        printf "  ${C_CYAN}5.${C_RESET} 导出 yamabiko 订阅链接 (tsubasa://) 与配置\n"
        printf "  ${C_CYAN}6.${C_RESET} 切换 IP 协议模式 (仅 IPv4 / 双栈 / IPv6 优先)\n"
        printf "  ${C_CYAN}7.${C_RESET} 切换部署预设模式 (QUIC 伪装 / 多端口跳跃)\n"
        printf "  ${C_GREEN}8.${C_RESET} Linux 网络内核一键调优 (BBR / 64MB缓冲 / TCP / 转发)\n"
        printf "  ${C_CYAN}9.${C_RESET} 管理多用户隔离 (peers.toml 热重载)\n"
        printf "  ${C_CYAN}10.${C_RESET} 重启 / 热重载 / 停止服务\n"
        printf "  ${C_CYAN}11.${C_RESET} 查看实时运行日志 (Ctrl+C 退出)\n"
        printf "  ${C_CYAN}12.${C_RESET} 更新本管理脚本\n"
        printf "  ${C_DIM}0.${C_RESET} 退出\n"
        printf "${C_BOLD}${C_BLUE}====================================================${C_RESET}\n"

        local sel
        sel="$(prompt_input "请选择操作编号 [0-12]" "0")"
        case "$sel" in
            1) do_install ;;
            2) do_upgrade ;;
            3) do_uninstall; break ;;
            4) show_status ;;
            5) show_links ;;
            6) switch_ip_mode ;;
            7) switch_preset_mode ;;
            8) do_tune ;;
            9) manage_peers ;;
            10)
                printf "\n  1) 无感热重载 (reload)\n  2) 重启服务 (restart)\n  3) 停止服务 (stop)\n  0) 返回\n\n"
                local act
                act="$(prompt_input "请选择操作 (1=热重载 / 2=重启 / 3=停止 / 0=返回)" "1")"
                case "$act" in
                    1) systemctl reload "$SERVICE_NAME" && ok "已触发无感热重载" ;;
                    2) systemctl restart "$SERVICE_NAME" && ok "已重启服务" ;;
                    3) systemctl stop "$SERVICE_NAME" && ok "已停止服务" ;;
                esac
                ;;
            11) journalctl -u "$SERVICE_NAME" -f -n 50 || true ;;
            12) do_self_update ;;
            0|"") break ;;
            *) warn "无效选项: ${sel}" ;;
        esac
    done
}

# ------------------------------------------------------------------------------
# 命令行帮助与参数解析
# ------------------------------------------------------------------------------
print_help() {
    cat <<EOF
tsubasa 一键安装 / 升级 / 卸载脚本 (tsubasa_wiki v${SCRIPT_VERSION})

用法:
  tsubasa [命令] [选项]

核心命令:
  install       一键安装并配置 tsubasa 到最佳可用状态
  upgrade       一键升级到最新官方内核（严格校验 + 无感热重载）
  uninstall     一键彻底卸载 tsubasa 及系统调优配置
  status        查看运行状态、硬件加速与实时在线统计
  link          导出 yamabiko 订阅链接 (tsubasa://) 与配置
  mode [模式]   一键切换部署预设模式（quic | multiport，免重装）
  ip [模式]     一键切换 IP 协议模式（ipv4 | dual | ipv6，免重装）
  tune [档位]   Linux 网络内核一键调优（auto | high | lite | nic | status | reset）
  peers         管理多用户隔离 (peers.toml)
  logs          实时查看 systemd 运行日志
  self-update   更新管理脚本自身
  menu          打开交互式管理面板（无参数时的默认行为）

常用选项:
  -y, --yes                 非交互静默模式（自动采用最佳默认参数）
  --mode <quic|multiport>   预设模式: quic (默认443伪装) 或 multiport (15300-15307多端口)
  --ip-mode <ipv4|dual|ipv6> IP 协议模式: ipv4 (推荐纯v4) | dual (双栈) | ipv6 (IPv6优先接入)
  --port <端口|端口段>       指定监听端口，如 443 或 15300-15307
  --sni <auto|域名[:端口]>   QUIC 伪装回落站点（默认 auto 动态适配，或填 www.fastly.com:443）
  --password <密码>          自定义连接密码（默认自动生成强随机密码）
  --host <IP|域名>           指定生成订阅链接时使用的公网地址
  --max-rate <速率>          设置 VPS 端口带宽上限，如 180M / 500M / 1G
  --conn-window <大小>       设置单客户端 streams 流控窗口上限（默认 64M，高 BDP 大内存可设 128M）
  --tune <auto|high|lite|skip> 内核网络调优档位（默认 auto 按内存自适应 + 安全加固，high=64MB 满血）
  --ipv6 <auto|on|off>      兼容旧参数（等价于 --ip-mode dual / ipv4）
  --c2c                     开启客户端内网互访 (client-to-client)
  --version <版本号>         指定安装或升级的版本号（如 v313.43）
  --mirror <URL>            GitHub 加速代理前缀（也可通过 GH_PROXY 环境变量设置）
  --skip-verify             跳过 SHA256SUMS 强校验（不推荐，仅调试使用）
  --keep-config             卸载时保留 /etc/tsubasa 配置目录
  -h, --help                显示此帮助信息

一键示例:
  一键安装:   bash <(curl -fsSL ${WIKI_RAW_URL}) install
  全自动安装: bash <(curl -fsSL ${WIKI_RAW_URL}) install -y
  切换模式:   tsubasa mode multiport   (或 tsubasa mode quic)
  网络调优:   bash <(curl -fsSL ${WIKI_RAW_URL}) tune
  一键升级:   bash <(curl -fsSL ${WIKI_RAW_URL}) upgrade
  一键卸载:   bash <(curl -fsSL ${WIKI_RAW_URL}) uninstall -y
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            install|upgrade|update|uninstall|remove|status|link|mode|ip|tune|sysctl|peers|logs|self-update|menu)
                ACTION="$1"
                shift
                if [[ "$ACTION" == "ip" && $# -gt 0 && "$1" =~ ^(ipv4|dual|ipv6)$ ]]; then
                    ACTION_ARG="$1"
                    shift
                elif [[ "$ACTION" == "mode" && $# -gt 0 && "$1" =~ ^(quic|multiport)$ ]]; then
                    ACTION_ARG="$1"
                    shift
                elif [[ ( "$ACTION" == "tune" || "$ACTION" == "sysctl" ) && $# -gt 0 && "$1" =~ ^(auto|high|64m|full|lite|8m|basic|nic|status|reset)$ ]]; then
                    ACTION_ARG="$1"
                    shift
                fi
                ;;
            -y|--yes)        AUTO_YES=1; shift ;;
            --keep-config)   KEEP_CONFIG=1; shift ;;
            --skip-verify)   SKIP_VERIFY=1; shift ;;
            --c2c)           OPT_C2C=1; shift ;;
            --mode)          OPT_MODE="${2:?--mode 需要参数}"; shift 2 ;;
            --ip-mode)       OPT_IP_MODE="${2:?--ip-mode 需要参数}"; shift 2 ;;
            --port)          OPT_PORT="${2:?--port 需要参数}"; shift 2 ;;
            --sni)           OPT_SNI="${2:?--sni 需要参数}"; shift 2 ;;
            --password)      OPT_PASSWORD="${2:?--password 需要参数}"; shift 2 ;;
            --host)          OPT_HOST="${2:?--host 需要参数}"; shift 2 ;;
            --max-rate)      OPT_MAX_RATE="${2:?--max-rate 需要参数}"; shift 2 ;;
            --conn-window)   OPT_CONN_WINDOW="${2:?--conn-window 需要参数}"; shift 2 ;;
            --tune)          OPT_TUNE="${2:?--tune 需要参数}"; shift 2 ;;
            --ipv6)          OPT_IPV6="${2:?--ipv6 需要参数}"; shift 2 ;;
            --version)       OPT_VERSION="${2:?--version 需要参数}"; shift 2 ;;
            --mirror)        GH_PROXY="${2:?--mirror 需要参数}"; validate_url_prefix "$GH_PROXY" || die "无效的 --mirror URL 前缀: ${GH_PROXY}"; shift 2 ;;
            -h|--help)       print_help; exit 0 ;;
            *)               die "未知参数: $1（使用 --help 查看用法）" ;;
        esac
    done
}

main() {
    parse_args "$@"
    case "$ACTION" in
        install)          do_install ;;
        upgrade|update)   do_upgrade ;;
        uninstall|remove) do_uninstall ;;
        status)           show_status ;;
        link)             show_links ;;
        mode)             switch_preset_mode "$ACTION_ARG" ;;
        ip)               switch_ip_mode "$ACTION_ARG" ;;
        tune|sysctl)      do_tune "$ACTION_ARG" ;;
        peers)            manage_peers ;;
        logs)             require_root; journalctl -u "$SERVICE_NAME" -f -n 50 ;;
        self-update)      do_self_update ;;
        menu)             show_menu ;;
        "")
            if is_interactive; then
                show_menu
            else
                # 非交互（例如管道 + -y）直接执行一键安装
                do_install
            fi
            ;;
    esac
}

main "$@"
