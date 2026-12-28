#!/usr/bin/env bash
# ============================================================
# PD-proxy — 多协议代理一键部署脚本 v4.2.8
# 协议: Snell v4/v5/v6（ShadowTLS 可选）| Hysteria2 | VLESS Reality | AnyTLS
# 仓库: https://github.com/DDIPP1005/PD-proxy
# ============================================================
# 架构：数据驱动 — 所有协议定义为元数据表，安装引擎统一处理
# 原则：零静默错误 — 每步失败显式报错退出，不再吞噬错误
# ============================================================
set -euo pipefail
umask 077

# bash 4.0+ 必需（关联数组）
[ "${BASH_VERSINFO[0]:-0}" -ge 4 ] || { echo "需要 Bash 4.0+（Debian/Ubuntu 默认满足；macOS /bin/bash 3.2 不支持），当前: ${BASH_VERSION:-unknown}" >&2; exit 1; }

VERSION="4.2.8"
DEFAULT_SCRIPT_URL="https://raw.githubusercontent.com/DDIPP1005/PD-proxy/main/install.sh"
SCRIPT_URL="${PD_SCRIPT_URL:-$DEFAULT_SCRIPT_URL}"
_PD_SCRIPT_SOURCE="${BASH_SOURCE[0]}"
case "$_PD_SCRIPT_SOURCE" in
    /*) ;;
    *) _PD_SCRIPT_SOURCE="$(cd "$(dirname "$_PD_SCRIPT_SOURCE")" && pwd)/$(basename "$_PD_SCRIPT_SOURCE")" ;;
esac

cli_usage_error() {
    echo "参数错误: $*" >&2
    echo "使用 --help 查看支持的命令" >&2
    exit 2
}

# 纯查询命令，不需要锁和 root
case "${1:-}" in
    --help|-h)
        [ "$#" -eq 1 ] || cli_usage_error "$1 不接受额外参数"
        cat <<EOF
PD-proxy v${VERSION} — 多协议代理一键部署

用法:
  pd                      交互菜单
  pd --install    <协议>   安装  pd --uninstall <协议> 卸载
  pd --check-update        只检查管理脚本与已安装组件的版本
  pd --upgrade    <组件>   只升级选定服务端（含独立的 shadowtls）
  pd --restart    <协议>   重启
  pd --stop/start <协议>   停止/启动
  pd --log        <协议>   日志  pd --config    <协议> 配置
  pd --config-all          全部配置  pd --export   导出
  pd --status              本地状态（不查公网 IP）  pd --show  详情
  pd --doctor [--json]     只读诊断（不代表真实客户端验收）
  pd --bbr                 开启BBR  pd --bbrv3     BBRv3内核
  pd --update              只更新管理脚本，代理服务继续运行
  pd --remove-all [--yes]  卸载全部
  pd --self-test          只读静态自检（上线前建议运行）
  交互菜单 → 端口转发     IPv4 / IPv6 / 域名，单端口或端口段，TCP / UDP / TCP+UDP
  pd --forward-refresh     仅刷新转发目标域名（需要 root）
  交互菜单 → 更新中心     查看版本、确认升级、查看更新历史
  终端自动适配宽度，NO_COLOR=1 可关闭颜色

协议: snell (Snell v4/v5/v6；ShadowTLS 可选且可后续启用/关闭) | hy2 | vless | anytls
升级组件: snell | shadowtls | hy2 | vless | anytls
Snell 仅在当前大版本内升级，v6 允许 Beta/RC。服务端升级可能中断连接。
协议回滚不完整时保留受保护的备份，请按提示先检查恢复情况。
重复安装默认保留现有配置和版本。切换 ShadowTLS 请用 Snell 管理菜单。
Snell v6 直连时可在 Snell 深入管理 [11] 切换 default / unshaped，确认后只重启 Snell。
Snell v6 新启用 ShadowTLS 时使用 unshaped（保留加密）。旧 unsafe-raw 节点可在
Snell 深入管理中选择 [11] 迁移，成功后需同步修改客户端模式。

增强选项(环境变量):
  PD_SNELL_MAJOR=4|5|6  PD_SNELL_MODE=shadowtls  PD_SNELL_TLS_VERSION=v3
  PD_SNELL_V6_MODE=default|unshaped（直连模式）  PD_HY2_HOP=5  PD_HY2_HOP_RANGE=30000-30100
  PD_SNELL_PORT=12345  PD_HY2_PORT=23456  PD_VLESS_PORT=34567  PD_ANYTLS_PORT=45678
  PD_VLESS_DEST=host:443  PD_VLESS_SNI=域名（默认目标域名，多项用逗号分隔，首项用于客户端）
  PD_VLESS_FP=chrome|firefox|safari|ios|randomized  传输仅支持 TCP + REALITY + Vision
  协议管理 → VLESS [8] 修改目标、SNI 或指纹。目标变更前检查 TLS 1.3、证书和 HTTP/2。
  PD_SNELL_MANUAL_TIMEOUT=6  PD_SNELL_PROBE_PARALLEL=12  PD_SNELL_VERSION=v6.0.0rc
  PD_BBR_BANDWIDTH=1000  PD_BBR_REGION=asia
  PD_LISTEN_FAMILY=auto  PD_PUBLIC_HOST=proxy.example.com
  PD_ANYTLS_BACKEND=sing-box|anytls-go  PD_ANYTLS_DOMAIN=node.example.com
  PD_ANYTLS_CERT_MODE=auto|existing|acme|self-signed  PD_ANYTLS_REUSE=auto|true|false
  PD_PUBLIC_IPV4=203.0.113.10  PD_PUBLIC_IPV6=2001:db8::10
  PD_STRICT_CHECKSUM=1  PD_SCRIPT_SHA256=<64位十六进制摘要>

示例:
  curl --proto '=https' --proto-redir '=https' -fsSLo /tmp/pd-install.sh ${DEFAULT_SCRIPT_URL}
  sudo bash /tmp/pd-install.sh
EOF
        exit 0 ;;
    --version|-v)
        [ "$#" -eq 1 ] || cli_usage_error "$1 不接受额外参数"
        echo "PD-proxy v${VERSION}"; exit 0 ;;
esac

# 无参数交互菜单不能用 `curl ... | bash`：stdin 会被脚本内容占用，菜单无法读取键盘。
# 带参数 CLI 允许非终端运行，便于自动化；持久化由 self_install 单独处理。
if [ "${PD_TEST_MODE:-0}" != "1" ] && [ "$#" -eq 0 ] && [ ! -t 0 ]; then
    echo "不能使用管道方式运行交互菜单，请改用：" >&2
    echo "  curl --proto '=https' --proto-redir '=https' -fsSLo /tmp/pd-install.sh ${DEFAULT_SCRIPT_URL}" >&2
    echo "  sudo bash /tmp/pd-install.sh" >&2
    exit 1
fi

# ============================================================
# 颜色 & 常量
# ============================================================
RED='\033[0;31m'; GREEN='\033[1;32m'; YELLOW='\033[0;33m'
CYAN='\033[1;36m'; MAGENTA='\033[1;35m'; BLUE='\033[1;34m'
BOLD='\033[1m'; DIM='\033[2m'; RESET='\033[0m'

# 管道、纯文本终端和显式禁用颜色时不输出控制序列。
UI_BADGE='\033[1;7;36m'
if [ ! -t 1 ] || [ -n "${NO_COLOR:-}" ] || [ "${TERM:-}" = dumb ]; then
    RED=''; GREEN=''; YELLOW=''; CYAN=''; MAGENTA=''; BLUE=''; BOLD=''; DIM=''; RESET=''
    UI_BADGE=''
fi

BASE_DIR="${PD_BASE_DIR:-/opt/pd}"
STATE_FILE="${PD_STATE_FILE:-$BASE_DIR/state}"
INSTALLED_BIN="${PD_INSTALLED_BIN:-/usr/local/bin/pd}"
SYSTEMD_DIR="${PD_SYSTEMD_DIR:-/etc/systemd/system}"
LOCK_FILE="${PD_LOCK_FILE:-/run/lock/pd-proxy.lock}"
SPEEDTEST_BIN="${PD_SPEEDTEST_BIN:-/usr/local/bin/speedtest}"

# 日志函数必须在锁之前定义；锁失败路径也会使用 die。
info()  { echo -e "${GREEN}[✓]${RESET} $*"; }
warn()  { echo -e "${YELLOW}[!]${RESET} $*"; }
err()   { echo -e "${RED}[✗]${RESET} $*" >&2; }
step()  { echo -e "${CYAN}[>]${RESET} $*"; }
title() { echo -e "\n${BOLD}${CYAN}$*${RESET}"; }
die()   { err "$@"; exit 1; }

# ============================================================
# 协议安装选项（环境变量 → 全局变量，被 install_protocol 读取）
# ============================================================

# Snell 选项
PD_OPT_SNELL_MAJOR="${PD_SNELL_MAJOR:-5}"                # 4 | 5 | 6
PD_OPT_SNELL_MODE="${PD_SNELL_MODE:-standard}"          # standard | shadowtls
PD_OPT_SNELL_V6_MODE="${PD_SNELL_V6_MODE:-default}"     # default | unshaped
PD_OPT_SNELL_TLS_SNI="${PD_SNELL_TLS_SNI:-www.microsoft.com}"
PD_OPT_SNELL_TLS_PASS="${PD_SNELL_TLS_PASS:-}"          # 空=自动生成
PD_OPT_SNELL_TLS_VERSION="${PD_SNELL_TLS_VERSION:-v3}"  # v3 | v2
if [ -z "${PD_SNELL_MAJOR:-}" ] && [ -n "${PD_SNELL_VERSION:-}" ]; then
    case "$PD_SNELL_VERSION" in
        v4.*) PD_OPT_SNELL_MAJOR=4 ;; v5.*) PD_OPT_SNELL_MAJOR=5 ;; v6.*) PD_OPT_SNELL_MAJOR=6 ;;
    esac
fi

# HY2 选项
PD_OPT_HY2_HOP="${PD_HY2_HOP:-0}"                       # 0=单端口, 3 或 5
PD_OPT_HY2_HOP_RANGE="${PD_HY2_HOP_RANGE:-}"             # start-end，优先于 PD_HY2_HOP

# VLESS 选项
PD_OPT_VLESS_DEST="${PD_VLESS_DEST:-addons.mozilla.org:443}"
PD_OPT_VLESS_SNI="${PD_VLESS_SNI:-${PD_OPT_VLESS_DEST%:*}}"
PD_OPT_VLESS_TRANSPORT="${PD_VLESS_TRANSPORT:-tcp}"
PD_OPT_VLESS_FP="${PD_VLESS_FP:-chrome}"                # chrome | firefox | safari | ios | randomized

# AnyTLS 选项
PD_OPT_ANYTLS_BACKEND="${PD_ANYTLS_BACKEND:-sing-box}"  # sing-box | anytls-go
PD_OPT_ANYTLS_DOMAIN="${PD_ANYTLS_DOMAIN:-${PD_PUBLIC_HOST:-}}"
PD_OPT_ANYTLS_CERT_MODE="${PD_ANYTLS_CERT_MODE:-auto}"  # auto | existing | acme | self-signed
PD_OPT_ANYTLS_CERT_PATH="${PD_ANYTLS_CERT_PATH:-}"
PD_OPT_ANYTLS_KEY_PATH="${PD_ANYTLS_KEY_PATH:-}"
PD_OPT_ANYTLS_PADDING="${PD_ANYTLS_PADDING:-standard}"  # standard/default/auto 或 none
PD_OPT_ANYTLS_SNI="${PD_ANYTLS_SNI:-${PD_OPT_ANYTLS_DOMAIN:-}}"
PD_OPT_ANYTLS_REUSE="${PD_ANYTLS_REUSE:-auto}"          # auto | true | false
PD_OPT_ANYTLS_SKIP_CERT_VERIFY="${PD_ANYTLS_SKIP_CERT_VERIFY:-0}"
PD_OPT_ANYTLS_SINGBOX_VERSION="${PD_ANYTLS_SINGBOX_VERSION:-}"

# 轻量化选项
PD_OPT_INSTALL_QR="${PD_INSTALL_QR:-0}"                  # 1=安装 qrencode 生成二维码

# 临时文件追踪（只清理自己创建的，不误删其他进程的文件）
declare -a _PD_TMPFILES=()
mktemp_pd() {
    local out_var="${1:-}" _pd_created_file
    [ -n "$out_var" ] || die "mktemp_pd 需要接收变量名"
    _pd_created_file=$(mktemp "${TMPDIR:-/tmp}/pd-XXXXXX") || die "创建临时文件失败"
    _PD_TMPFILES+=("$_pd_created_file")
    printf -v "$out_var" '%s' "$_pd_created_file"
}
mktemp_dir_pd() {
    local out_var="${1:-}" _pd_created_dir
    [ -n "$out_var" ] || die "mktemp_dir_pd 需要接收变量名"
    _pd_created_dir=$(mktemp -d "${TMPDIR:-/tmp}/pd-dir-XXXXXX") || die "创建临时目录失败"
    _PD_TMPFILES+=("$_pd_created_dir")
    printf -v "$out_var" '%s' "$_pd_created_dir"
}
cleanup_tmpfiles() {
    cleanup_tmpfiles_from 0
}
cleanup_tmpfiles_from() {
    local start="${1:-0}" i f
    for ((i=start; i<${#_PD_TMPFILES[@]}; i++)); do
        f="${_PD_TMPFILES[$i]:-}"
        if [ -n "$f" ]; then
            rm -rf -- "$f"
            _PD_TMPFILES[$i]=""
        fi
    done
    return 0
}
trap cleanup_tmpfiles EXIT

atomic_write_file() {
    local path="$1" mode="${2:-600}" dir base tmp
    dir=$(dirname "$path")
    base=$(basename "$path")
    [ -d "$dir" ] || { err "目标目录不存在: $dir"; return 1; }
    [ ! -L "$path" ] || { err "拒绝原子覆盖符号链接: $path"; return 1; }
    [ ! -e "$path" ] || [ -f "$path" ] || { err "目标不是普通文件: $path"; return 1; }
    tmp=$(mktemp "$dir/.${base}.XXXXXX") || return 1
    chmod "$mode" "$tmp" || { rm -f "$tmp"; return 1; }
    if ! cat > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if [ "$(id -u)" = 0 ]; then
        chown root:root "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    mv -f "$tmp" "$path" || { rm -f "$tmp"; return 1; }
}

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print tolower($1)}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print tolower($1)}'
    else
        return 1
    fi
}

validate_https_url() {
    case "$1" in
        https://*) return 0 ;;
        *) err "拒绝非 HTTPS URL: $1"; return 1 ;;
    esac
}

curl_https() {
    if [ "${_PD_VERSION_QUERY:-0}" = 1 ]; then
        command curl -q --proto '=https' --proto-redir '=https' "$@" --retry 0 --connect-timeout 3 --max-time 10
    else
        command curl --proto '=https' --proto-redir '=https' "$@"
    fi
}

verify_expected_sha256() {
    local file="$1" expected="$2" label="$3" actual
    expected=$(printf '%s' "$expected" | tr 'A-F' 'a-f')
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || { err "$label 的 SHA-256 格式无效"; return 1; }
    actual=$(sha256_file "$file") || { err "缺少 SHA-256 工具，无法校验 $label"; return 1; }
    [ "$actual" = "$expected" ] || { err "$label SHA-256 不匹配"; return 1; }
}

github_release_digest() {
    local repo="$1" tag="$2" asset="$3"
    curl_https -fsS --retry 2 --connect-timeout 10 --max-time 30 \
        "https://api.github.com/repos/${repo}/releases/tags/${tag}" 2>/dev/null \
        | awk -v asset="$asset" '
            /"name"[[:space:]]*:/ {
                line=$0; sub(/^.*"name"[[:space:]]*:[[:space:]]*"/, "", line); sub(/".*$/, "", line)
                wanted=(line == asset)
            }
            wanted && /"digest"[[:space:]]*:[[:space:]]*"sha256:/ {
                line=$0; sub(/^.*"digest"[[:space:]]*:[[:space:]]*"sha256:/, "", line); sub(/".*$/, "", line)
                print tolower(line); exit
            }
        '
}

verify_release_checksum() {
    local file="$1" label="$2" repo="${3:-}" tag="${4:-}" asset="${5:-}" digest=""
    if [ -n "$repo" ] && [ -n "$tag" ] && [ -n "$asset" ]; then
        digest=$(github_release_digest "$repo" "$tag" "$asset" || true)
    fi
    if [ -n "$digest" ]; then
        verify_expected_sha256 "$file" "$digest" "$label" || return 1
        info "$label 已按 GitHub release 官方 digest 校验"
        return 0
    fi
    if [ "${PD_STRICT_CHECKSUM:-0}" = 1 ]; then
        err "$label 未发布可读取的官方 SHA-256 digest；严格模式拒绝继续"
        return 1
    fi
    warn "$label 未提供可读取的官方 SHA-256 digest；仅完成 HTTPS、大小和格式校验"
}

download_https() {
    local url="$1" dest="$2" label="$3" repo="${4:-}" tag="${5:-}" asset
    validate_https_url "$url" || return 1
    curl_https -fSL# --retry 3 --connect-timeout 15 --max-time 300 -o "$dest" "$url" || return 1
    asset=${url##*/}
    verify_release_checksum "$dest" "$label" "$repo" "$tag" "$asset"
}

archive_paths_are_safe() {
    local path
    while IFS= read -r path; do
        case "$path" in
            /*|../*|*/../*|*/..) err "压缩包包含不安全路径: $path"; return 1 ;;
        esac
    done
}

extract_zip_binary() {
    local archive="$1" expected="$2" target="$3" label="$4" tmpdir source rc=0
    local tmp_start=${#_PD_TMPFILES[@]}
    unzip -Z1 "$archive" | archive_paths_are_safe || return 1
    mktemp_dir_pd tmpdir
    if ! unzip -q "$archive" -d "$tmpdir"; then
        rc=1
    elif find "$tmpdir" -type l -print -quit | grep -q .; then
        err "$label 压缩包包含符号链接，拒绝安装"
        rc=1
    else
        source=$(find "$tmpdir" -type f -name "$expected" -print -quit) || rc=1
        if [ "$rc" -eq 0 ] && [ -z "$source" ]; then
            err "$label 压缩包缺少 $expected"
            rc=1
        fi
        if [ "$rc" -eq 0 ]; then
            install -m 0755 "$source" "$target" || rc=1
        fi
    fi
    cleanup_tmpfiles_from "$tmp_start"
    return "$rc"
}

# 写锁只在变更动作执行期间持有。/run/lock 由 root 管理，且拒绝符号链接。
_PD_LOCK_DEPTH=0
write_lock_acquire() {
    if [ "$_PD_LOCK_DEPTH" -gt 0 ]; then
        _PD_LOCK_DEPTH=$((_PD_LOCK_DEPTH + 1))
        return 0
    fi
    local lock_dir
    command -v flock >/dev/null 2>&1 || die "缺少 flock，无法安全执行写操作"
    lock_dir=$(dirname "$LOCK_FILE")
    mkdir -p "$lock_dir" || die "无法创建锁目录: $lock_dir"
    [ ! -L "$lock_dir" ] || die "拒绝使用符号链接锁目录: $lock_dir"
    [ ! -L "$LOCK_FILE" ] || die "拒绝使用符号链接锁文件: $LOCK_FILE"
    [ ! -e "$LOCK_FILE" ] || [ -f "$LOCK_FILE" ] || die "锁路径不是普通文件: $LOCK_FILE"
    exec 200<>"$LOCK_FILE" || die "无法打开写锁: $LOCK_FILE"
    chmod 600 "$LOCK_FILE" || { exec 200>&-; die "无法保护写锁: $LOCK_FILE"; }
    flock -n 200 || { exec 200>&-; die "已有 PD-proxy 写操作在运行，请稍后再试"; }
    _PD_LOCK_DEPTH=1
}

write_lock_release() {
    local rc=0
    [ "$_PD_LOCK_DEPTH" -gt 0 ] || return 0
    _PD_LOCK_DEPTH=$((_PD_LOCK_DEPTH - 1))
    [ "$_PD_LOCK_DEPTH" -eq 0 ] || return 0
    flock -u 200 || rc=$?
    exec 200>&- || { [ "$rc" -ne 0 ] && return "$rc"; return 1; }
    return "$rc"
}

write_worker_operation_allowed() {
    case "$1" in
        snell_migrate_shadowtls_mode|snell_switch_direct_mode|vless_reconfigure) return 0 ;;
        self_install|install_protocol|uninstall_protocol|upgrade_protocol|restart_service|stop_service|start_service|run_export|enable_bbr|enable_bbrv3_kernel|remove_all|snell_enable_shadowtls|snell_disable_shadowtls|snell_reconfigure_shadowtls|forward_change|forward_remove_all)
            return 0 ;;
        *) [ "${_PD_WRITE_TEST_MODE:-${PD_TEST_MODE:-0}}" = 1 ] ;;
    esac
}

write_worker_save_state() {
    local dest="$1" name
    : > "$dest" || return 1
    for name in SCRIPT_URL BASE_DIR STATE_FILE INSTALLED_BIN SYSTEMD_DIR LOCK_FILE SPEEDTEST_BIN \
        OS_ID OS_PRETTY OS_FAMILY ARCH IP IP6 PUBLIC_HOST MEM_TOTAL MEM_AVAIL \
        PD_OPT_SNELL_MAJOR PD_OPT_SNELL_MODE PD_OPT_SNELL_V6_MODE \
        PD_OPT_SNELL_TLS_SNI PD_OPT_SNELL_TLS_PASS PD_OPT_SNELL_TLS_VERSION \
        PD_OPT_HY2_HOP PD_OPT_HY2_HOP_RANGE PD_OPT_VLESS_DEST PD_OPT_VLESS_SNI \
        PD_OPT_VLESS_TRANSPORT PD_OPT_VLESS_FP \
        PD_OPT_ANYTLS_BACKEND PD_OPT_ANYTLS_DOMAIN PD_OPT_ANYTLS_CERT_MODE PD_OPT_ANYTLS_CERT_PATH PD_OPT_ANYTLS_KEY_PATH \
        PD_OPT_ANYTLS_PADDING PD_OPT_ANYTLS_SNI PD_OPT_ANYTLS_REUSE PD_OPT_ANYTLS_SKIP_CERT_VERIFY PD_OPT_ANYTLS_SINGBOX_VERSION \
        PD_OPT_INSTALL_QR $(compgen -A variable PD_); do
        case "$name" in
            ''|*[!A-Za-z0-9_]*) continue ;;
        esac
        declare -p "$name" >> "$dest" 2>/dev/null || true
    done
}

run_write_worker() {
    local operation="${1:-}" worker_dir state_file override_file rc test_mode tmp_start=${#_PD_TMPFILES[@]}
    test_mode="${_PD_WRITE_TEST_MODE:-${PD_TEST_MODE:-0}}"
    [ -n "$operation" ] || { err "写操作缺少目标函数"; return 1; }
    case "$operation" in
        [A-Za-z_]* ) [[ "$operation" != *[!A-Za-z0-9_]* ]] || { err "无效的写操作函数"; return 1; } ;;
        *) err "无效的写操作函数"; return 1 ;;
    esac
    write_worker_operation_allowed "$operation" || { err "拒绝未注册的写操作: $operation"; return 1; }
    declare -f "$operation" >/dev/null 2>&1 || { err "写操作函数不存在: $operation"; return 1; }

    mktemp_dir_pd worker_dir
    state_file="$worker_dir/state.sh"
    override_file="$worker_dir/operation.sh"
    write_worker_save_state "$state_file" || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    : > "$override_file" || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    if [ "$test_mode" = 1 ]; then
        # Tests may replace exactly the requested operation.  Never export the
        # script's function namespace into a privileged child.
        declare -f "$operation" > "$override_file" \
            || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    fi

    # Privileged mode ignores BASH_ENV and inherited exported functions; only
    # the explicit state and (in tests) single-operation override are loaded.
    PD_TEST_MODE=1 "$BASH" -p -euo pipefail -c '
        source "$1"
        source "$2"
        [ ! -s "$3" ] || source "$3"
        _PD_WRITE_TEST_MODE="$4"
        _PD_IN_WRITE_WORKER=1
        trap "cleanup_tmpfiles_from 0" EXIT
        exec 200>&-
        shift 4
        "$@"
    ' pd-write-worker "$_PD_SCRIPT_SOURCE" "$state_file" "$override_file" "$test_mode" "$@"
    rc=$?
    cleanup_tmpfiles_from "$tmp_start"
    return "$rc"
}

run_write_locked() {
    local rc release_rc=0 had_errexit=0
    [[ $- == *e* ]] && had_errexit=1

    # A new Bash process is required: if/|| and set +e suppression propagates
    # through functions, compound commands, subshells, and command
    # substitutions in Bash 5.2.  A nested worker starts another fresh Bash
    # without reacquiring the lock still held by the original parent.
    set +e
    if [ "${_PD_IN_WRITE_WORKER:-0}" = 1 ]; then
        run_write_worker "$@"
        rc=$?
    else
        write_lock_acquire
        rc=$?
        if [ "$rc" -eq 0 ]; then
            run_write_worker "$@"
            rc=$?
        fi
        write_lock_release
        release_rc=$?
        if [ "$release_rc" -ne 0 ]; then
            err "释放写锁失败"
            [ "$rc" -ne 0 ] || rc=$release_rc
        fi
    fi
    [ "$had_errexit" -eq 0 ] || set -e
    return "$rc"
}

# ============================================================
# 公共工具
# ============================================================

check_root() {
    [ "$(id -u)" = "0" ] || die "请用 root 运行: sudo bash install.sh"
}

detect_os() {
    if [ -f /etc/os-release ]; then
        OS_ID=$(sed -n 's/^ID=//p' /etc/os-release 2>/dev/null | tr -d '"' || echo "unknown")
        OS_PRETTY=$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release 2>/dev/null | tr -d '"' || echo "unknown")
    else
        OS_ID="unknown"
        OS_PRETTY="unknown"
    fi
    case "$OS_ID" in
        debian|ubuntu) OS_FAMILY="debian" ;;
        *) die "仅支持 Debian/Ubuntu，当前系统: $OS_ID" ;;
    esac
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)  ARCH="amd64" ;;
        aarch64|arm64) ARCH="arm64" ;;
        *) die "不支持的架构: $(uname -m)" ;;
    esac
}

valid_ipv4() {
    local ip="$1" a b c d
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS=. read -r a b c d <<< "$ip"
    for o in "$a" "$b" "$c" "$d"; do
        [ "$o" -ge 0 ] 2>/dev/null && [ "$o" -le 255 ] || return 1
    done
    return 0
}

valid_ipv6() {
    local ip="$1" expanded part compressed=0 groups=0
    local -a _ipv6_parts=()
    [[ "$ip" == *:* ]] || return 1
    [[ "$ip" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
    [[ "$ip" != *:::* ]] || return 1
    [[ "$ip" != :* || "$ip" == ::* ]] || return 1
    [[ "$ip" != *: || "$ip" == *:: ]] || return 1
    if [[ "$ip" == *::* ]]; then
        [[ "${ip#*::}" != *::* ]] || return 1
        compressed=1
        expanded=${ip/::/:x:}
    else
        expanded="$ip"
    fi
    IFS=: read -r -a _ipv6_parts <<< "$expanded"
    for part in "${_ipv6_parts[@]}"; do
        [ -n "$part" ] || continue
        [ "$part" = x ] && continue
        [[ "$part" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
        groups=$((groups + 1))
    done
    if [ "$compressed" = 1 ]; then
        [ "$groups" -lt 8 ]
    else
        [ "$groups" -eq 8 ]
    fi
}

fetch_public_ip() {
    local family="$1" validator="$2" url ip first="" replies=0
    for url in "https://ifconfig.me/ip" "https://api.ipify.org" "https://icanhazip.com"; do
        ip=$(curl_https "-${family}" -fsS --connect-timeout 2 --max-time 5 "$url" 2>/dev/null) || continue
        ip=${ip%$'\r'}
        if [ -n "$ip" ] && "$validator" "$ip"; then
            replies=$((replies + 1))
            if [ -z "$first" ]; then
                first="$ip"
            elif [ "$ip" != "$first" ]; then
                warn "公网 IPv${family} 来源结果不一致，已拒绝使用自动探测地址" >&2
                return 2
            fi
        fi
    done
    [ "$replies" -gt 0 ] || return 1
    printf '%s\n' "$first"
}

get_ip() {
    IP=""; IP6=""; PUBLIC_HOST=""
    if [ -n "${PD_PUBLIC_HOST:-}" ]; then
        validate_hostname "$PD_PUBLIC_HOST" "PD_PUBLIC_HOST"
        PUBLIC_HOST="$PD_PUBLIC_HOST"
    elif [ -n "${PD_ANYTLS_DOMAIN:-}" ] && [ "${PD_ANYTLS_BACKEND:-sing-box}" = sing-box ]; then
        # PD_ANYTLS_DOMAIN public host fallback
        validate_hostname "$PD_ANYTLS_DOMAIN" "PD_ANYTLS_DOMAIN"
        PUBLIC_HOST="$PD_ANYTLS_DOMAIN"
    fi
    if [ -n "${PD_PUBLIC_IPV4:-}" ]; then
        valid_ipv4 "$PD_PUBLIC_IPV4" || die "PD_PUBLIC_IPV4 不是有效 IPv4 地址"
        IP="$PD_PUBLIC_IPV4"
    elif [ -z "$PUBLIC_HOST" ]; then
        IP=$(fetch_public_ip 4 valid_ipv4 || true)
    fi
    if [ -n "${PD_PUBLIC_IPV6:-}" ]; then
        valid_ipv6 "$PD_PUBLIC_IPV6" || die "PD_PUBLIC_IPV6 不是有效 IPv6 地址"
        IP6="$PD_PUBLIC_IPV6"
    elif [ -z "$PUBLIC_HOST" ]; then
        IP6=$(fetch_public_ip 6 valid_ipv6 || true)
    fi
    return 0
}

get_mem() {
    MEM_TOTAL=$(free -m 2>/dev/null | awk '/^Mem:/{print $2}' || echo "0")
    MEM_AVAIL=$(free -m 2>/dev/null | awk '/^Mem:/{print $NF}' || echo "0")
}

has_ipv6() {
    # 不用 grep -q：在 pipefail 下，多地址输出会令上游 ip 因 SIGPIPE 失败。
    ip -6 addr show scope global 2>/dev/null | grep 'inet6 ' >/dev/null
}

bindv6only_value() {
    local value
    value=$(sysctl -n net.ipv6.bindv6only 2>/dev/null || cat /proc/sys/net/ipv6/bindv6only 2>/dev/null || echo 1)
    case "$value" in 0|1) printf '%s\n' "$value" ;; *) printf '1\n' ;; esac
}

prepare_listen_family() {
    local requested="${PD_LISTEN_FAMILY:-auto}" bindonly
    case "$requested" in auto|ipv4|ipv6|dual) ;; *) die "PD_LISTEN_FAMILY 仅支持 auto|ipv4|ipv6|dual" ;; esac
    bindonly=$(bindv6only_value)
    case "$requested" in
        auto)
            if has_ipv6 && [ "$bindonly" = 0 ]; then
                PD_EFFECTIVE_LISTEN_FAMILY=dual
                PD_LISTEN_HOST="::"
            else
                PD_EFFECTIVE_LISTEN_FAMILY=ipv4
                PD_LISTEN_HOST="0.0.0.0"
            fi ;;
        ipv4) PD_EFFECTIVE_LISTEN_FAMILY=ipv4; PD_LISTEN_HOST="0.0.0.0" ;;
        ipv6)
            has_ipv6 || die "PD_LISTEN_FAMILY=ipv6，但系统没有全局 IPv6 地址"
            PD_EFFECTIVE_LISTEN_FAMILY=ipv6; PD_LISTEN_HOST="::" ;;
        dual)
            has_ipv6 || die "PD_LISTEN_FAMILY=dual，但系统没有全局 IPv6 地址"
            PD_EFFECTIVE_LISTEN_FAMILY=dual; PD_LISTEN_HOST="::"
            [ "$bindonly" = 0 ] || warn "net.ipv6.bindv6only=1；将启动后实测双栈，若程序未自行关闭 IPV6_V6ONLY 则回滚" ;;
    esac
}

prepare_snell_listen_family() {
    local major="$1" shadowtls_enabled="${2:-0}"
    local requested="${PD_LISTEN_FAMILY:-auto}"
    if [ "$major" != 6 ] && [ "$shadowtls_enabled" != 1 ]; then
        case "$requested" in
            auto) PD_LISTEN_FAMILY=ipv4 ;;
            ipv4) ;;
            ipv6|dual) die "普通 Snell v${major} 不支持 IPv6/dual 监听；请使用 ipv4、Snell v6，或在 ShadowTLS 外层提供双栈" ;;
            *) die "PD_LISTEN_FAMILY 仅支持 auto|ipv4|ipv6|dual" ;;
        esac
    fi
    prepare_listen_family
}

listen_endpoint() {
    local port="$1"
    case "$PD_LISTEN_HOST" in *:*) printf '[%s]:%s' "$PD_LISTEN_HOST" "$port" ;; *) printf '%s:%s' "$PD_LISTEN_HOST" "$port" ;; esac
}

require_public_endpoint() {
    [ -n "${PUBLIC_HOST:-}" ] || [ -n "${IP:-}" ] || [ -n "${IP6:-}" ] || die "无法得到一致、有效的公网地址；请设置 PD_PUBLIC_HOST/PD_PUBLIC_IPV4/PD_PUBLIC_IPV6"
}

output_hosts() {
    local key="$1" allow4 allow6 port service transport
    OUTPUT_HOST4=""; OUTPUT_HOST6=""
    # Recheck sockets even for old state: cached flags may have been inferred.
    allow4=0; allow6=0
    port=$(state_get "$key" port 2>/dev/null || true)
    case "$key" in
        snell) service=snell; transport=tcp; [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && service=shadowtls-snell ;;
        hy2) service=hysteria2; transport=udp ;;
        vless) service=xray; transport=tcp ;;
        anytls) service=anytls; transport=tcp ;;
        *) return 1 ;;
    esac
    if [[ "$port" =~ ^[0-9]+$ ]] && systemctl is-active --quiet "$service" 2>/dev/null; then
        service_port_family_listening "$port" "$transport" "$service" ipv4 && allow4=1
        service_port_family_listening "$port" "$transport" "$service" ipv6 && allow6=1
    fi
    # A hostname may resolve to either family; use a verified numeric address
    # when only one family is confirmed (TLS SNI is configured separately).
    if [ -n "${PUBLIC_HOST:-}" ] && [ "$allow4" = 1 ] && [ "$allow6" = 1 ]; then
        OUTPUT_HOST4=$(format_proxy_host "$PUBLIC_HOST")
        return 0
    fi
    # 设置域名后 get_ip 不预查 IP。单栈时只补查已确认监听的地址族，保留原 SNI。
    if [ -n "${PUBLIC_HOST:-}" ]; then
        if [ "$allow4" = 1 ] && [ -z "${IP:-}" ]; then
            IP=$(fetch_public_ip 4 valid_ipv4) || { err "无法确认公网 IPv4，请设置 PD_PUBLIC_IPV4"; return 1; }
        elif [ "$allow6" = 1 ] && [ -z "${IP6:-}" ]; then
            IP6=$(fetch_public_ip 6 valid_ipv6) || { err "无法确认公网 IPv6，请设置 PD_PUBLIC_IPV6"; return 1; }
        fi
    fi
    [ "$allow4" = 1 ] && [ -n "${IP:-}" ] && OUTPUT_HOST4=$(format_proxy_host "$IP")
    [ "$allow6" = 1 ] && [ -n "${IP6:-}" ] && OUTPUT_HOST6=$(format_proxy_host "$IP6")
    [ -n "$OUTPUT_HOST4" ] || [ -n "$OUTPUT_HOST6" ] || {
        err "没有与实际监听地址族匹配的已验证公网地址，拒绝生成配置"
        return 1
    }
}

select_output_hosts() {
    local key="$1"
    output_hosts "$key" || return 1
    if [ -z "${OUTPUT_HOST4:-}" ]; then
        OUTPUT_HOST4="${OUTPUT_HOST6:-}"
        OUTPUT_HOST6=""
    elif [ "${OUTPUT_HOST6:-}" = "$OUTPUT_HOST4" ]; then
        OUTPUT_HOST6=""
    fi
    [ -n "${OUTPUT_HOST4:-}" ] || {
        err "没有可用的主输出地址，拒绝生成配置"
        return 1
    }
}

format_proxy_host() {
    local host="$1"
    case "$host" in
        *:*) printf '[%s]' "$host" ;;
        *) printf '%s' "$host" ;;
    esac
}

# Surge uses separate host and port fields; URI IPv6 brackets do not belong here.
format_surge_host() {
    local host="$1"
    case "$host" in
        \[*:*\]) host="${host#\[}"; host="${host%\]}" ;;
    esac
    printf '%s' "$host"
}

check_nftables() {
    # Hysteria2 端口跳跃需要 nftables (内核 4.18+, nf_tables 模块)
    # 先做轻量检测
    if ! command -v nft >/dev/null 2>&1; then
        return 1
    fi
    # 功能验证：尝试创建/删除临时 table，确认 nftables 真实可用
    local test_table="pd_nft_test_$$"
    if nft add table inet "$test_table" 2>/dev/null && nft delete table inet "$test_table" 2>/dev/null; then
        return 0
    fi
    return 1
}

detect_virt() {
    # 检测虚拟化环境：OpenVZ/Virtuozzo/LXC 无法加载内核模块，影响 BBR 和 nftables
    local virt=""
    if [ -f /proc/vz/veinfo ] || [ -d /proc/vz ]; then
        virt="openvz"
    elif grep -qa 'container=lxc' /proc/1/environ 2>/dev/null; then
        virt="lxc"
    elif systemd-detect-virt -c 2>/dev/null | grep -q 'lxc'; then
        virt="lxc"
    fi
    [ -n "$virt" ] && echo "$virt" || echo "none"
}

check_disk() {
    local need_mb="$1"
    local avail_kb
    mkdir -p /opt
    avail_kb=$(df -k /opt 2>/dev/null | awk 'NR==2{print $4}' || echo "0")
    [ "$avail_kb" -gt $((need_mb * 1024)) ] || die "磁盘空间不足，需要 ${need_mb}MB，剩余 $((avail_kb / 1024))MB"
}

rand_port() {
    local attempts=0
    while [ $attempts -lt 100 ]; do
        local p=$(( $(od -An -N2 -tu2 /dev/urandom | tr -d ' ') % 50001 + 10000 ))
        if ! get_all_ports | awk -v p="$p" '$1 == p { found=1 } END { exit found ? 0 : 1 }'; then
            # 额外检查：确保端口未被非 PD 服务占用
            if port_in_use "$p"; then
                attempts=$((attempts + 1))
                continue
            fi
            # 候选生成后再复检状态，避免并发或多行输出造成冲突。
            state_port_range_conflict "$p" "$p" "" && { attempts=$((attempts + 1)); continue; }
            echo "$p"
            return 0
        fi
        attempts=$((attempts + 1))
    done
    die "无法分配空闲端口（10000-60000），请手动指定"
}

rand_port_range() {
    local count="$1" attempts=0 max_base p end busy
    [[ "$count" =~ ^[0-9]+$ ]] || die "端口范围数量无效: $count"
    [ "$count" -ge 1 ] || die "端口范围数量无效: $count"
    max_base=$((60000 - count + 1))
    [ "$max_base" -ge 10000 ] || die "端口范围过大，无法在 10000-60000 内自动分配"
    while [ $attempts -lt 200 ]; do
        p=$(( $(od -An -N2 -tu2 /dev/urandom | tr -d ' ') % (max_base - 10000 + 1) + 10000 ))
        end=$((p + count - 1))
        if state_port_range_conflict "$p" "$end" ""; then
            attempts=$((attempts + 1))
            continue
        fi
        busy=$(system_port_range_conflict "$p" "$end" || true)
        if [ -n "$busy" ]; then
            attempts=$((attempts + 1))
            continue
        fi
        state_port_range_conflict "$p" "$end" "" && { attempts=$((attempts + 1)); continue; }
        echo "$p"
        return 0
    done
    die "无法分配连续空闲端口范围（${count} 个端口），请手动指定 PD_HY2_HOP_RANGE"
}

rand_pass() {
    openssl rand -hex 16 2>/dev/null || date +%s%N | sha256sum | cut -d' ' -f1
}

gen_uuid() {
    cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen 2>/dev/null || {
        printf '%08x-%04x-%04x-%04x-%04x%08x\n' \
            $((RANDOM<<16|RANDOM)) $RANDOM $((RANDOM%0x10000)) \
            $((RANDOM%0x4000+0x4000)) $((RANDOM%0x4000+0x8000)) \
            $((RANDOM<<16|RANDOM))
    }
}

json_escape() {
    local s="$1"
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    printf '%s' "$s"
}

url_escape() {
    local s="$1" i c out=""
    for ((i=0; i<${#s}; i++)); do
        c="${s:i:1}"
        case "$c" in
            [a-zA-Z0-9.~_-]) out+="$c" ;;
            *) printf -v out '%s%%%02X' "$out" "'$c" ;;
        esac
    done
    printf '%s' "$out"
}

# 只读 GitHub 发布对象的顶层 tag_name，不把嵌套字段或正文示例当成版本。
json_tag_name() {
    LC_ALL=C awk '
        {
            line=$0
            while (match(line, /"([^"\\]|\\.)*"|[][{}]/)) {
                token=substr(line,RSTART,RLENGTH)
                line=substr(line,RSTART+RLENGTH)
                if (depth==0 && (token!="{" || seen++)) { bad=1; exit }
                if (token=="{" || token=="[") stack[++depth]=token
                else if (token=="}" || token=="]") {
                    if (stack[depth--] != (token=="}" ? "{" : "[")) { bad=1; exit }
                } else if (depth==1 && token=="\"tag_name\"" && line ~ /^[[:space:]]*:/) {
                    tag=line
                    if (++count>1 || !sub(/^[[:space:]]*:[[:space:]]*"/,"",tag)) { bad=1; exit }
                    sub(/".*$/,"",tag)
                }
            }
        }
        END { if (bad || depth!=0 || count!=1) exit 1; print tag }
    '
}

release_failure_hint() {
    case "$1" in
        2) if [ "$2" = hy2 ]; then echo "GitHub 未返回有效的 app/v2.x.y 发布标签"
           else echo "GitHub 未返回有效的 vX.Y.Z 发布标签"; fi ;;
        6) echo "无法解析 GitHub 域名，请检查 DNS" ;;
        7) echo "无法连接 GitHub API，请检查网络" ;;
        22) echo "GitHub API 请求失败，请检查更新源或请求限额" ;;
        28) echo "GitHub API 请求超时，请稍后重试" ;;
        47) echo "GitHub API 跳转过多，请检查更新源" ;;
        60) echo "GitHub HTTPS 证书验证失败" ;;
        64) echo "指定的 sing-box 版本格式无效" ;;
        *) echo "GitHub API 传输中断或失败，请检查网络" ;;
    esac
}

github_release_version() {
    local repo="$1" component="$2" payload tag curl_rc
    # 先确认 curl 完整退出，避免管道吞掉错误或者解析到半截响应。
    payload=$(curl_https -fsSL --max-redirs 3 --retry 3 --max-time 15 \
        "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null) || {
        curl_rc=$?
        case "$curl_rc" in 6|7|22|28|47|60) ;; *) curl_rc=1 ;; esac
        err "$repo 版本查询失败，$(release_failure_hint "$curl_rc" "$component")"
        return "$curl_rc"
    }
    tag=$(json_tag_name <<< "$payload") || tag=""
    if [ "$component" = hy2 ]; then
        [[ "$tag" =~ ^app/v2\.[0-9]{1,8}\.[0-9]{1,8}$ ]] || tag=""
    else
        [[ "$tag" =~ ^v[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$ ]] || tag=""
    fi
    [ -n "$tag" ] || { err "$repo 版本查询失败，$(release_failure_hint 2 "$component")"; return 2; }
    printf '%s\n' "${tag#app/}"
}

snell_manual_html() {
    local timeout
    timeout=$(snell_manual_timeout)
    # 英文Markdown包含官方资产链接且更新最快；中文页可能返回200但内容滞后，不能放在首位。
    curl_https -fsSL --connect-timeout 2 --max-time "$timeout" "https://kb.nssurge.com/surge-knowledge-base/release-notes/snell.md" 2>/dev/null \
        || curl_https -fsSL --connect-timeout 2 --max-time "$timeout" "https://kb.nssurge.com/surge-knowledge-base/zh/release-notes/snell.md" 2>/dev/null \
        || curl_https -fsSL --connect-timeout 2 --max-time "$timeout" "https://kb.nssurge.com/surge-knowledge-base/zh/release-notes/snell" 2>/dev/null \
        || curl_https -fsSL --connect-timeout 2 --max-time "$timeout" "https://manual.nssurge.com/others/snell.html" 2>/dev/null \
        || true
}

snell_arch() {
    case "$ARCH" in
        amd64) echo "amd64" ;;
        arm64) echo "aarch64" ;;
        *) echo "$ARCH" ;;
    esac
}

snell_manual_timeout() {
    local timeout="${PD_SNELL_MANUAL_TIMEOUT:-6}"
    [[ "$timeout" =~ ^[0-9]+$ ]] || timeout=6
    [ "$timeout" -lt 2 ] && timeout=2
    [ "$timeout" -gt 15 ] && timeout=15
    echo "$timeout"
}

snell_probe_candidates() {
    local major="$1" minor patch
    local max_minor="${PD_SNELL_PROBE_MINOR_MAX:-9}"
    local max_patch="${PD_SNELL_PROBE_PATCH_MAX:-12}"
    [[ "$max_minor" =~ ^[0-9]+$ ]] || max_minor=9
    [[ "$max_patch" =~ ^[0-9]+$ ]] || max_patch=12
    [ "$max_minor" -gt 20 ] && max_minor=20
    [ "$max_patch" -gt 50 ] && max_patch=50
    # Snell v6 预发布阶段依次经历 beta / rc；优先探测 rc，再探测 beta，最后探测正式版命名。
    if [ "$major" = 6 ]; then
        local prerelease beta
        printf 'v6.0.0rc\n'
        for ((prerelease=30; prerelease>=1; prerelease--)); do
            printf 'v6.0.0rc%s\n' "$prerelease"
        done
        for ((beta=30; beta>=1; beta--)); do
            printf 'v6.0.0b%s\n' "$beta"
        done
    fi
    for ((minor=max_minor; minor>=0; minor--)); do
        for ((patch=max_patch; patch>=0; patch--)); do
            printf 'v%s.%s.%s\n' "$major" "$minor" "$patch"
        done
    done
}

snell_probe_latest() {
    local major="$1" batch_size="${PD_SNELL_PROBE_PARALLEL:-12}"
    [[ "$batch_size" =~ ^[0-9]+$ ]] || batch_size=12
    [ "$batch_size" -lt 2 ] && batch_size=2
    [ "$batch_size" -gt 32 ] && batch_size=32

    local -a batch=()
    local probe found
    while IFS= read -r probe; do
        batch+=("$probe")
        if [ "${#batch[@]}" -ge "$batch_size" ]; then
            found=$(snell_probe_batch "${batch[@]}" || true)
            if [ -n "$found" ]; then
                echo "$found"
                return 0
            fi
            batch=()
        fi
    done < <(snell_probe_candidates "$major")
    if [ "${#batch[@]}" -gt 0 ]; then
        found=$(snell_probe_batch "${batch[@]}" || true)
        if [ -n "$found" ]; then
            echo "$found"
            return 0
        fi
    fi
    return 1
}

snell_cache_get() {
    local major="$1" cache_file="$2" cached=""
    [ -s "$cache_file" ] || return 1
    cached=$(sed -n '1p' "$cache_file" 2>/dev/null || true)
    if [[ "$cached" =~ ^v${major}\.[0-9]+\.[0-9]+[a-z0-9]*$ ]]; then
        echo "$cached"
        return 0
    fi
    warn "忽略无效 Snell 缓存版本: $cached" >&2
    return 1
}

snell_probe_batch() {
    local tmpdir probe probe_url pid result=""
    local -a pids=()
    tmpdir=$(mktemp -d /tmp/pd-snell-probe-XXXXXX)
    for probe in "$@"; do
        (
            trap - EXIT ERR
            probe_url="https://dl.nssurge.com/snell/snell-server-${probe}-linux-$(snell_arch).zip"
            curl_https -fsI --retry 2 --retry-all-errors --retry-delay 1 --connect-timeout 1 --max-time 8 "$probe_url" >/dev/null 2>&1 \
                && printf '%s\n' "$probe" > "$tmpdir/${probe}"
        ) &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "$pid" 2>/dev/null || true
    done
    local -a result_files=("$tmpdir"/*)
    if [ -e "${result_files[0]}" ]; then
        result=$(snell_version_sort < <(printf '%s\n' "${result_files[@]}" | while IFS= read -r f; do sed -n '1p' "$f"; done) | head -1 || true)
        rm -rf "$tmpdir"
        [ -n "$result" ] && echo "$result" && return 0
        return 1
    fi
    rm -rf "$tmpdir"
    return 1
}

snell_strict_latest_msg() {
    local major="$1"
    echo "Snell ${major} 最新版检测失败：$(snell_manual_timeout) 秒内无法读取 Snell KB/手册。严格最新版模式下拒绝 fallback；可重试或设置 PD_SNELL_MANUAL_TIMEOUT=10"
}

snell_manual_fail_msg() {
    local major="$1"
    echo "Snell ${major} 可用版本检测失败，请检查网络或手动指定: PD_SNELL_VERSION=v${major}.x.x"
}

version_sort_keys() {
    awk '
        {
            original=$0; value=$0; sub(/^v/, "", value)
            split(value, part, ".")
            patch=part[3] part[4]; suffix=""; patch_num=patch+0
            sub(/^[0-9]+/, "", patch); suffix=patch
            sub(/^-/, "", suffix); sub(/^beta/, "b", suffix); sub(/\./, "", suffix)
            channel=0; prerelease=0
            if (suffix == "") {
                channel=3
            } else if (suffix == "rc") {
                channel=2
            } else if (suffix ~ /^rc[0-9]+$/) {
                channel=2; sub(/^rc/, "", suffix); prerelease=suffix+0
            } else if (suffix ~ /^b[0-9]*$/) {
                channel=1; sub(/^b/, "", suffix); prerelease=suffix+0
            }
            printf "v%09d%09d%09d%d%09d %s\n", part[1]+0, part[2]+0, patch_num, channel, prerelease, original
        }
    '
}

snell_version_sort() {
    version_sort_keys | LC_ALL=C sort -k1,1r | awk '{print $2}'
}

valid_update_version() {
    [[ "$1" =~ ^v?[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}(-?(b|beta|rc)(\.?[0-9]{1,8})?)?$ ]]
}

update_version_order() {
    valid_update_version "$1" && valid_update_version "$2" || return 1
    printf '%s\n' "$1" "$2" | version_sort_keys | awk '
        NR == 1 { installed=$1 }
        NR == 2 { print ($1 == installed ? "same" : ($1 > installed ? "newer" : "older")) }
    '
}

require_version() {
    local ver="$1" label="$2"
    [ -n "$ver" ] || die "$label 版本为空，已停止安装，避免下载错误 URL"
}

script_file_version() {
    # 只解析唯一的静态版本声明，绝不 source 或执行下载的脚本。
    awk -F '"' '
        /^VERSION=/ {
            if (++count != 1 || $0 !~ /^VERSION="[0-9]+\.[0-9]+\.[0-9]+"[[:space:]]*$/) exit 1
            split($2, parts, /\./)
            for (i=1; i<=3; i++) if (length(parts[i]) > 8 || parts[i] ~ /^0[0-9]/) exit 1
            version=$2
        }
        END {
            if (count != 1 || version == "") exit 1
            print version
        }
    ' "$1" 2>/dev/null
}

state_field_from_line() {
    local field="$1"
    tr ' ' '\n' | sed -n "s/^${field}=//p" | head -1
}

conf_value() {
    local key="$1" file="$2"
    sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//p" "$file" 2>/dev/null | head -1
}

yaml_value() {
    local key="$1" file="$2"
    sed -n "s/^[[:space:]]*${key}:[[:space:]]*//p" "$file" 2>/dev/null | head -1
}

json_value() {
    local key="$1" file="$2"
    sed -n "s/.*\"${key}\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$file" 2>/dev/null | head -1
}

unit_arg_value() {
    local arg="$1" file="$2"
    local value
    value=$(tr ' ' '\n' < "$file" 2>/dev/null | awk -v arg="$arg" '$0 == arg { getline; print; exit }') || return 1
    [ -n "$value" ] || return 1
    systemd_unescape_arg "$value"
}

unit_password_value() {
    unit_arg_value "--password" "$1"
}

systemd_escape_arg() {
    local s="$1"
    case "$s" in
        *[[:space:]\"\\%]* ) die "systemd 参数包含不支持的字符: $s" ;;
    esac
    s=${s//\$/\$\$}
    printf '%s' "$s"
}

systemd_unescape_arg() {
    local s="$1" out="" c next i
    for ((i=0; i<${#s}; i++)); do
        c=${s:i:1}
        if [ "$c" = '$' ]; then
            next=${s:i+1:1}
            [ "$next" = '$' ] || return 1
            out+='$'
            i=$((i + 1))
        else
            out+="$c"
        fi
    done
    printf '%s' "$out"
}

validate_hostname() {
    local value="$1" label="$2"
    [[ "$value" =~ ^[A-Za-z0-9.-]+$ ]] || die "$label 格式无效: $value"
}

validate_hostport() {
    local value="$1" label="$2"
    [[ "$value" =~ ^[A-Za-z0-9.-]+:[0-9]{1,5}$ ]] || die "$label 格式无效，应为 host:port: $value"
    local port="${value##*:}"
    [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || die "$label 端口无效: $port"
}

validate_port() {
    local value="$1" label="$2"
    [[ "$value" =~ ^[0-9]{1,5}$ ]] || die "$label 必须是 1-65535 的端口号: $value"
    [ "$value" -ge 1 ] && [ "$value" -le 65535 ] || die "$label 端口超出范围: $value"
}

port_in_use() {
    local port="$1"
    ss_port_listening "$port" tcp && return 0
    ss_port_listening "$port" udp && return 0
    return 1
}

ss_port_listening() {
    local port="$1" transport="$2" flag
    case "$transport" in tcp) flag=-ltn ;; udp) flag=-lun ;; *) return 2 ;; esac
    ss -H "$flag" 2>/dev/null | awk -v port="$port" '
        {
            addr=$4
            sub(/%[^:]*:/, ":", addr)
            if (addr ~ (":" port "$")) found=1
        }
        END { exit found ? 0 : 1 }
    '
}

service_port_listening() {
    local port="$1" transport="$2" service="$3" flag pid
    case "$transport" in tcp) flag=-ltnp ;; udp) flag=-lunp ;; *) return 2 ;; esac
    pid=$(systemctl show -p MainPID --value "$service" 2>/dev/null) || return 1
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    ss -H "$flag" 2>/dev/null | awk -v port="$port" -v pid="$pid" '
        {
            addr=$4
            sub(/%[^:]*:/, ":", addr)
            if (addr ~ (":" port "$")) {
                marker="pid=" pid "([,)]|$)"
                if ($0 ~ marker) found=1
            }
        }
        END { exit found ? 0 : 1 }
    '
}

bindv6only_confirmed_value() {
    local value
    if value=$(sysctl -n net.ipv6.bindv6only 2>/dev/null); then
        :
    elif value=$(cat /proc/sys/net/ipv6/bindv6only 2>/dev/null); then
        :
    else
        return 1
    fi
    case "$value" in 0|1) printf '%s\n' "$value" ;; *) return 1 ;; esac
}

# Print 1/0 when the family can be confirmed as listening/not listening.
# In strict mode an IPv6 wildcard does not prove whether its socket accepts
# IPv4: IPV6_V6ONLY is per-socket and may override net.ipv6.bindv6only.
_service_port_family_probe() {
    local mode="$1" port="$2" transport="$3" service="$4" family="$5"
    local flag family_flag pid sockets
    case "$mode" in strict|compat) ;; *) return 2 ;; esac
    case "$transport" in tcp) flag=-ltnp ;; udp) flag=-lunp ;; *) return 2 ;; esac
    case "$family" in ipv4) family_flag=-4 ;; ipv6) family_flag=-6 ;; *) return 2 ;; esac
    pid=$(systemctl show -p MainPID --value "$service" 2>/dev/null) || return 2
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 2
    sockets=$(ss -H "$family_flag" "$flag" 2>/dev/null) || return 2
    if printf '%s\n' "$sockets" | awk -v port="$port" -v pid="$pid" '
        {
            addr=$4
            marker="pid=" pid "([,)]|$)"
            if ($0 !~ marker || addr !~ (":" port "$")) next
            found=1
        }
        END { exit found ? 0 : 1 }
    '; then
        printf '1\n'
        return 0
    fi
    if [ "$family" != ipv4 ]; then
        printf '0\n'
        return 0
    fi
    # The -6 filter makes ambiguous ss output such as *:443 unambiguously IPv6.
    sockets=$(ss -H -6 "$flag" 2>/dev/null) || return 2
    if printf '%s\n' "$sockets" | awk -v port="$port" -v pid="$pid" '
        {
            addr=$4
            marker="pid=" pid "([,)]|$)"
            if ($0 !~ marker || addr !~ (":" port "$")) next
            if (addr ~ /^\[::\]:/ || addr ~ /^:::/ || addr ~ /^\*:/) found=1
        }
        END { exit found ? 0 : 1 }
    '; then
        # Xray may use a single dual-stack TCP socket. Only its per-socket
        # flag is evidence here, never the host-wide bindv6only default.
        if [ "$service" = xray ] && [ "$transport" = tcp ]; then
            sockets=$(ss -H -6 -ltnp -e 2>/dev/null) || return 2
            awk -v pid="$pid" -v port="$port" '
                $4 == "[::]:" port || $4 == ":::" port || $4 == "*:" port {
                    if ($0 !~ ("pid=" pid "([,)]|$)")) next
                    matches++
                    for (i=6; i<=NF; i++) {
                        if ($i == "v6only:0") dual++
                        if ($i == "v6only:1") single++
                    }
                }
                END {
                    if (matches == 1 && dual == 1 && !single) print 1
                    else if (matches == 1 && single == 1 && !dual) print 0
                    else exit 2
                }
            ' <<< "$sockets" || return 2
            return 0
        fi
        return 2
    else
        printf '0\n'
    fi
}

service_port_family_probe() {
    _service_port_family_probe strict "$@"
}

service_port_family_compat_probe() {
    _service_port_family_probe compat "$@"
}

service_port_family_listening() {
    local actual
    actual=$(service_port_family_probe "$@") || return $?
    [ "$actual" = 1 ]
}

verify_and_record_listen_families() {
    local key="$1" port="$2" transport="$3" service="$4" got4=unknown got6=unknown
    got4=$(service_port_family_probe "$port" "$transport" "$service" ipv4) || got4=unknown
    got6=$(service_port_family_probe "$port" "$transport" "$service" ipv6) || got6=unknown
    case "${PD_EFFECTIVE_LISTEN_FAMILY:-auto}" in
        ipv4) [ "$got4" = 1 ] && [ "$got6" = 0 ] || { err "服务未实现仅 IPv4 监听（IPv4=$got4 IPv6=${got6}）"; return 1; } ;;
        ipv6) [ "$got6" = 1 ] && [ "$got4" = 0 ] || { err "服务未实现仅 IPv6 监听（IPv4=$got4 IPv6=${got6}）"; return 1; } ;;
        dual) [ "$got4" = 1 ] && [ "$got6" = 1 ] || { err "服务未实际提供双栈监听（IPv4=$got4 IPv6=${got6}）"; return 1; } ;;
        auto) [ "$got4" = 1 ] || [ "$got6" = 1 ] || return 1 ;;
    esac
    [ "${5:-}" != verify_only ] || return 0
    [ "$got4" = 1 ] || got4=0
    [ "$got6" = 1 ] || got6=0
    state_set "$key" listen_ipv4 "$got4" || return 1
    state_set "$key" listen_ipv6 "$got6" || return 1
    state_set "$key" listen_family "${PD_EFFECTIVE_LISTEN_FAMILY:-auto}"
}

protocol_transport() {
    case "$1" in
        hy2) echo udp ;;
        snell|vless|anytls) echo tcp ;;
        *) return 1 ;;
    esac
}

system_port_range_conflict() {
    local start="$1" end="$2" p
    for ((p=start; p<=end; p++)); do
        if port_in_use "$p"; then
            echo "$p"
            return 0
        fi
    done
    return 1
}

port_var_name() {
    local proto="$1" key
    key=$(pkey "$proto")
    printf 'PD_%s_PORT' "$(echo "$key" | tr '[:lower:]' '[:upper:]')"
}

set_protocol_port() {
    local proto="$1" port="$2" port_var
    validate_port "$port" "端口"
    port_var=$(port_var_name "$proto")
    printf -v "$port_var" '%s' "$port"
}

# 菜单只用终端已有能力。每次进入页面重新测量，读取失败时采用窄屏布局。
UI_WIDE=0
UI_COLS=40
ui_measure() {
    local cols="${COLUMNS:-}" size
    if [ -t 0 ] && size=$(stty size 2>/dev/null); then
        cols=${size##* }
    fi
    UI_WIDE=0
    UI_COLS=40
    if [[ "$cols" =~ ^[1-9][0-9]{1,3}$ ]]; then UI_COLS=$cols; fi
    if [ "$UI_COLS" -ge 64 ]; then UI_WIDE=1; fi
}

ui_section() {
    local rule='────────'
    if [ "$UI_WIDE" = 1 ]; then
        rule='────────────────────'
    elif [ "$(ui_cells "$1")" -gt "$((UI_COLS - 12))" ]; then
        printf '\n  %b%s%b\n' "$CYAN" "$1" "$RESET"
        return 0
    fi
    printf '\n  %b%s%b  %b%s%b\n' "$CYAN" "$1" "$RESET" "$DIM" "$rule" "$RESET"
}

ui_page() {
    ui_measure
    ui_section "$1"
    printf '\n'
}

ui_item() {
    printf '  %b[%s]%b %s' "${3:-$CYAN}" "$1" "$RESET" "$2"
}

ui_option() {
    ui_item "$1" "$2" "${3:-$CYAN}"
    if [ -n "${4:-}" ]; then printf '  %b%s%b' "$DIM" "$4" "$RESET"; fi
    printf '\n'
}

# 仅用于固定的 ASCII / 中文菜单标签。UTF-8 汉字占 3 字节、2 列。
ui_cells() {
    local LC_ALL=C label="$1" ascii
    ascii=${label//[! -~]/}
    printf '%s' "$(( (${#label} * 2 + ${#ascii}) / 3 ))"
}

ui_pad() {
    local cells
    cells=$(ui_cells "$1")
    if [ "$cells" -lt "$2" ]; then printf '%*s' "$(($2 - cells))" ''; else printf ' '; fi
}

ui_pair() {
    ui_item "$1" "$2"
    if [ "$UI_WIDE" = 1 ]; then
        ui_pad "$2" "$((25 - ${#1}))"
    else
        printf '\n'
    fi
    ui_option "$3" "$4" "${5:-$CYAN}"
}

ui_nav() {
    printf '\n  %b[B] %s    [Q] 退出%b\n' "$DIM" "${1:-返回}" "$RESET"
}

ui_prompt() {
    if [ "$UI_WIDE" = 1 ]; then printf '\n'; fi
    printf '  %b>%b %s ' "$CYAN" "$RESET" "${1:-请选择}"
}

# UI-only readers. EOF/B returns 2; Q exits without changing resources.
menu_choice() {
    local out="$1" allowed="$2" fallback="${3:-}" reply
    while true; do
        IFS= read -r reply || { _PD_MENU_CANCELLED=1; return 2; }
        reply="${reply:-$fallback}"
        case "$reply" in q|Q) info "已退出"; exit 0 ;; b) reply=B ;; esac
        case "$reply" in *[[:space:]]*) reply="" ;; esac
        case " $allowed " in
            *" $reply "*)
                [ "$reply" != B ] || { _PD_MENU_CANCELLED=1; return 2; }
                printf -v "$out" '%s' "$reply"; return 0 ;;
        esac
        warn "无效选择，请重新输入（B 返回，Q 退出）"
        printf '  选择: '
    done
}

menu_field() {
    local out="$1" label="$2" fallback="$3" validator="$4" reply
    shift 4
    while true; do
        printf '  %s%s（B 返回，Q 退出）: ' "$label" "${fallback:+ [$fallback]}"
        IFS= read -r reply || { _PD_MENU_CANCELLED=1; return 2; }
        case "$reply" in b|B) _PD_MENU_CANCELLED=1; return 2 ;; q|Q) info "已退出"; exit 0 ;; esac
        reply="${reply:-$fallback}"
        if ( "$validator" "$reply" "$@" ); then
            printf -v "$out" '%s' "$reply"; return 0
        fi
        warn "请重新填写此项，其他输入已保留"
    done
}

menu_existing_file() {
    [ -n "$1" ] && [ -s "$1" ] || { err "请选择存在且非空的文件"; return 1; }
}

menu_pause() {
    local ignored
    if [ -t 0 ] && [ -t 1 ]; then
        printf '\n按回车返回菜单...'
        IFS= read -r ignored || true
    fi
    return 0
}

menu_action() {
    local rc had_errexit=0
    [[ $- == *e* ]] && had_errexit=1
    _PD_MENU_CANCELLED=0
    set +e
    "$@"
    rc=$?
    [ "$had_errexit" = 0 ] || set -e
    case "$rc" in
        0) info "操作结束，请查看上方结果" ;;
        2)
            if [ "${_PD_MENU_CANCELLED:-0}" = 1 ]; then
                info "已取消"
            else
                err "操作未完成（退出码 2）；请查看上方失败步骤和回滚结果"
                warn "下一步可运行 pd --doctor"
            fi ;;
        *) err "操作未完成（退出码 ${rc}）；请查看上方失败步骤和回滚结果"
           warn "下一步可运行 pd --doctor；请勿在回滚不完整时继续变更" ;;
    esac
    menu_pause
    return 0
}

prompt_protocol_port() {
    local proto="$1" name port_var port pc
    name=$(pname "$proto")
    port_var=$(port_var_name "$proto")
    while true; do
        ui_page "$name / 监听端口"
        ui_option 1 自动分配 "$CYAN" 推荐
        ui_option 2 自定义端口
        ui_nav
        ui_prompt '请选择 [1]'
        menu_choice pc "1 2 B" 1 || return $?
        case "$pc" in
            2)
                menu_field port "端口 (1-65535)" "" validate_port "端口" || return $?
                if state_port_range_conflict "$port" "$port" "$(pkey "$proto")"; then
                    warn "端口 $port 已被其它 PD 协议使用，请换一个端口"
                    continue
                fi
                if port_in_use "$port"; then
                    warn "端口 $port 已被占用，请换一个端口"
                    continue
                fi
                printf -v "$port_var" '%s' "$port"
                return 0 ;;
            [Bb]) return 1 ;;
            [Qq]) info "再见 👋"; exit 0 ;;
            *) unset "$port_var"; return 0 ;;
        esac
    done
}

apply_hy2_hop_range() {
    local range="$1" start end count
    [[ "$range" =~ ^[0-9]{1,5}-[0-9]{1,5}$ ]] || die "HY2 跳跃范围格式应为 start-end，例如 30000-30100"
    start="${range%-*}"
    end="${range#*-}"
    validate_port "$start" "HY2 跳跃起始端口"
    validate_port "$end" "HY2 跳跃结束端口"
    [ "$end" -ge "$start" ] || die "HY2 跳跃范围结束端口必须大于等于起始端口"
    count=$((end - start + 1))
    [ "$count" -ge 3 ] || die "HY2 跳跃范围至少需要 3 个端口"
    [ "$count" -le 1000 ] || die "HY2 跳跃范围最多 1000 个端口，避免防火墙规则过重"
    if state_port_range_conflict "$start" "$end" "hy2"; then
        die "HY2 跳跃范围 $range 与其它已安装 PD 协议端口冲突"
    fi
    local busy_port
    busy_port=$(system_port_range_conflict "$start" "$end" || true)
    [ -z "$busy_port" ] || die "HY2 跳跃范围 $range 中的端口 $busy_port 已被系统占用"
    set_protocol_port hy2 "$start"
    PD_OPT_HY2_HOP="$count"
    PD_OPT_HY2_HOP_RANGE="$range"
}

validate_hy2_hop() {
    if [ -n "${PD_OPT_HY2_HOP_RANGE:-}" ]; then
        apply_hy2_hop_range "$PD_OPT_HY2_HOP_RANGE"
    fi
    [[ "$PD_OPT_HY2_HOP" =~ ^[0-9]+$ ]] || die "PD_HY2_HOP 必须是数字，当前: $PD_OPT_HY2_HOP"
    if [ "$PD_OPT_HY2_HOP" -ne 0 ] && [ "$PD_OPT_HY2_HOP" -lt 3 ]; then
        die "PD_HY2_HOP 只能为 0 或 >=3，当前: $PD_OPT_HY2_HOP"
    fi
    [ "$PD_OPT_HY2_HOP" -le 1000 ] || die "PD_HY2_HOP 最多 1000，避免防火墙规则过重"
}

# Match the entire table, not just the presence of one expected redirect.
# Used by both the manager and the standalone systemd helper.
hy2_hop_inspect() {
    local port="$1" count="$2" mode="${3:-owned}" tables listing expected
    _HY2_HOP_PRESENT=0
    [[ "$port" =~ ^[1-9][0-9]{0,4}$ && "$count" =~ ^[1-9][0-9]{0,3}$ ]] || return 1
    (( count >= 3 && count <= 1000 && port + count - 1 <= 65535 )) || return 1
    tables=$(nft list tables 2>/dev/null) || return 1
    if ! grep -Fxq 'table inet pd_hy2_hop' <<< "$tables"; then return 0; fi
    [ "$mode" != absent ] || return 1
    listing=$(nft list table inet pd_hy2_hop 2>/dev/null) || return 1
    listing=$(awk 'NF { $1=$1; printf "%s%s", sep, $0; sep=" " }' <<< "$listing") || return 1
    listing=${listing/priority -100;/priority dstnat;}
    expected="table inet pd_hy2_hop { chain prerouting { type nat hook prerouting priority dstnat; policy accept; udp dport ${port}-$((port + count - 1)) redirect to :${port}"
    [ "$mode" = legacy ] || expected+=' comment "PD-proxy:hy2-hop"'
    [ "$listing" = "$expected } }" ] || return 1
    _HY2_HOP_PRESENT=1
}

hy2_hop_runtime() {
    local action="$1" port="$2" count="$3"
    hy2_hop_inspect "$port" "$count" || {
        echo 'HY2 跳跃规则查询失败或整表与 PD 记录不符，拒绝修改' >&2
        return 1
    }
    case "$action" in
        remove)
            [ "$_HY2_HOP_PRESENT" = 0 ] || nft delete table inet pd_hy2_hop ;;
        apply)
            [ "$_HY2_HOP_PRESENT" = 0 ] || return 0
            # Exclusive creation prevents merging into a newly appeared foreign table.
            nft -f - <<EOF
create table inet pd_hy2_hop
add chain inet pd_hy2_hop prerouting { type nat hook prerouting priority dstnat; policy accept; }
add rule inet pd_hy2_hop prerouting udp dport ${port}-$((port + count - 1)) redirect to :${port} comment "PD-proxy:hy2-hop"
EOF
            ;;
        *) return 2 ;;
    esac
}

# The old PartOf unit deletes the table on stop, including implicit stops
# caused by restarting hysteria2. Check it before issuing any systemctl action.
hy2_hop_preflight() {
    local unit="$SYSTEMD_DIR/pd-hy2-hop.service" dir port count commands nft_bin mode=absent
    count=$(state_get hy2 hop) || return 1
    if [ ! -e "$unit" ] && [ ! -L "$unit" ]; then
        assert_unit_name_available pd-hy2-hop || return 1
        [ "${count:-0}" -ge 3 ] 2>/dev/null || return 0
    else
        unit_is_pd_owned "$unit" && [ "$(state_get hy2 hop_owned)" = 1 ] \
            || { err "HY2 跳跃服务所有权无法确认"; return 1; }
        dir=$(pdir hy2)
        [ -d "$dir" ] && [ ! -L "$dir" ] || { err "HY2 跳跃目录不可用"; return 1; }
        commands=$(grep -E '^[[:space:]]*Exec[A-Za-z]+[[:space:]]*=' "$unit") || return 1
        nft_bin=$(command -v nft) || { err "无法检查 HY2 跳跃表，缺少 nft"; return 1; }
        if [ "$commands" = "ExecStart=$dir/hop.sh apply"$'\n'"ExecStop=$dir/hop.sh remove" ]; then
            mode=owned
            [ -f "$dir/hop.sh" ] && [ ! -L "$dir/hop.sh" ] \
                && grep -Fxq '# PD-proxy:hy2-hop' "$dir/hop.sh" || { err "HY2 跳跃执行脚本所有权未知"; return 1; }
        elif [ "$commands" = "ExecStart=$nft_bin -f $dir/hop.nft"$'\n'"ExecStop=-$nft_bin delete table inet pd_hy2_hop" ]; then
            mode=legacy
        else
            err "HY2 跳跃服务执行方式未知，拒绝修改"
            return 1
        fi
    fi
    port=$(state_get hy2 port) || return 1
    hy2_hop_inspect "$port" "$count" "$mode" || { err "HY2 跳跃表含外来规则、范围不符或查询失败，拒绝修改"; return 1; }
    if [ "$mode" = legacy ]; then
        [ -f "$dir/hop.nft" ] && [ ! -L "$dir/hop.nft" ] \
            && [ "$(cat "$dir/hop.nft")" = "table inet pd_hy2_hop {
  chain prerouting {
    type nat hook prerouting priority dstnat; policy accept;
    udp dport ${port}-$((port + count - 1)) redirect to :${port}
  }
}" ] || { err "旧版 HY2 跳跃规则与状态不符，拒绝修改"; return 1; }
    fi
}

setup_hy2_hop_rules() {
    local base_port="$1" hop_count="$2" dir unit="$SYSTEMD_DIR/pd-hy2-hop.service"
    [ "$hop_count" -ge 3 ] 2>/dev/null || return 0
    dir=$(pdir hy2)
    [ ! -L "$dir" ] && [ ! -L "$dir/hop.sh" ] || { err "拒绝使用符号链接的 HY2 跳跃路径"; return 1; }
    if [ -e "$dir/hop.sh" ]; then
        [ -f "$dir/hop.sh" ] && grep -Fxq '# PD-proxy:hy2-hop' "$dir/hop.sh" \
            || { err "拒绝覆盖非 PD-proxy 的 HY2 跳跃脚本"; return 1; }
    fi
    if [ -e "$unit" ] || [ -L "$unit" ]; then
        hy2_hop_preflight || return 1
        if grep -q '^ExecStop=-' "$unit"; then
            # Finish the validated legacy stop before switching to marked rules.
            systemctl stop pd-hy2-hop || return 1
        fi
    else
        assert_unit_name_available pd-hy2-hop || return 1
        hy2_hop_inspect "$base_port" "$hop_count" absent || { err "HY2 跳跃表已存在或查询失败"; return 1; }
    fi
    mkdir -p "$dir" || return 1
    {
        printf '%s\n' '#!/usr/bin/env bash' '# PD-proxy:hy2-hop' 'set -euo pipefail'
        declare -f hy2_hop_inspect hy2_hop_runtime
        printf 'hy2_hop_runtime "$1" %q %q\n' "$base_port" "$hop_count"
    } | atomic_write_file "$dir/hop.sh" 700 || return 1
    atomic_write_file "$unit" 644 <<EOF || return 1
[Unit]
Description=PD-proxy: Hysteria2 port hopping nft rules
After=network.target
Before=hysteria2.service
PartOf=hysteria2.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$dir/hop.sh apply
ExecStop=$dir/hop.sh remove

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload || return 1
    systemctl enable pd-hy2-hop >/dev/null || die "启用 HY2 hop unit 失败"
    systemctl restart pd-hy2-hop || die "HY2 端口跳跃规则加载失败"
    state_set hy2 hop_owned 1 || die "记录 HY2 hop 所有权失败"
}

write_hy2_systemd() {
    local svc="$1" bin="$2" args="$3"
    atomic_write_file "$SYSTEMD_DIR/${svc}.service" 644 <<EOF
[Unit]
Description=PD-proxy: ${svc}
After=network.target pd-hy2-hop.service
Wants=pd-hy2-hop.service

[Service]
Type=simple
ExecStart=${bin} ${args}
Restart=always
RestartSec=5
LimitNOFILE=32768
NoNewPrivileges=yes
ProtectSystem=full
ProtectHome=yes
RestrictAddressFamilies=AF_INET AF_INET6
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF
}

clear_hy2_hop_rules() {
    local unit="$SYSTEMD_DIR/pd-hy2-hop.service"
    hy2_hop_preflight || return 1
    [ -e "$unit" ] || return 0
    systemctl disable --now pd-hy2-hop || return 1
    # An inactive oneshot may have left a table behind. Reinspect it first.
    hy2_hop_preflight || return 1
    if [ "$_HY2_HOP_PRESENT" = 1 ]; then nft delete table inet pd_hy2_hop || return 1; fi
    rm -f "$unit" || return 1
    systemctl daemon-reload
}

extract_targz_binary() {
    local archive="$1" expected="$2" target="$3" label="$4" tmpdir source rc=0
    tar -tzf "$archive" | archive_paths_are_safe || return 1
    mktemp_dir_pd tmpdir
    if ! tar -xzf "$archive" -C "$tmpdir"; then
        rc=1
    elif find "$tmpdir" -type l -print -quit | grep -q .; then
        err "$label 压缩包包含符号链接，拒绝安装"
        rc=1
    else
        source=$(find "$tmpdir" -type f -name "$expected" -print -quit) || rc=1
        if [ -z "${source:-}" ]; then
            err "$label 压缩包未找到 $expected"
            rc=1
        else
            install -m 0755 -o root -g root "$source" "$target" || rc=1
        fi
    fi
    return "$rc"
}

verify_download() {
    local file="$1" label="$2" min_bytes="${3:-100000}"
    if [ ! -f "$file" ]; then
        die "$label 下载失败：文件不存在"
    fi
    local size
    size=$(stat -c%s "$file" 2>/dev/null || stat -f%z "$file" 2>/dev/null || echo "0")
    if [ "$size" -lt "$min_bytes" ]; then
        die "$label 下载失败：文件大小异常（${size} bytes < ${min_bytes}）"
    fi
    # 验证可执行头（ELF magic = \x7fELF）
    if ! head -c 4 "$file" | grep -q $'\x7fELF'; then
        die "$label 损坏：不是有效的 ELF 二进制文件"
    fi
}

verify_port() {
    local port="$1" service="$2" transport="${3:-tcp}"
    sleep 2
    systemctl is-active --quiet "$service" 2>/dev/null || {
        err "服务 $service 未运行"
        return 1
    }
    if ! service_port_listening "$port" "$transport" "$service"; then
        err "端口 $port/$transport 未由服务 $service 的 MainPID 监听"
        warn "查看日志: journalctl -u $service -n 30 --no-pager"
        return 1
    fi
    info "服务 $service 与端口 $port/${transport} 检查通过；尚未完成真实客户端代理验收"
}

verify_hy2_hop() {
    local port="$1" count="$2"
    verify_port "$port" hysteria2 udp || return 1
    systemctl is-active --quiet pd-hy2-hop 2>/dev/null || { err "HY2 hop unit 未运行"; return 1; }
    hy2_hop_inspect "$port" "$count" && [ "$_HY2_HOP_PRESENT" = 1 ] || {
        err "HY2 跳跃规则缺失、所有权未知或范围与状态不匹配"
        return 1
    }
}

verify_shadowtls_stack() {
    local ext_port="$1" int_port="$2"
    verify_port "$int_port" snell tcp || return 1
    verify_port "$ext_port" shadowtls-snell tcp || return 1
}

verify_running_protocol() {
    local proto="$1" key svc port transport public_svc stored_family inner_port hop
    key=$(pkey "$proto")
    svc=$(psvc "$proto")
    port=$(state_get "$key" port) || return 1
    [ -n "$port" ] || { err "$(pname "$proto") 端口状态缺失"; return 1; }

    if [ "$proto" = snell ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        inner_port=$(conf_value listen "$(pdir snell)/snell.conf" | sed 's/.*://')
        [ -n "$inner_port" ] || { err "Snell 内层监听端口缺失"; return 1; }
        if [ "${3:-}" = shadowtls-snell ]; then
            # 回滚前公网前端已经停止，只核验仍应运行的内层。
            verify_port "$inner_port" snell tcp
            return $?
        fi
        verify_shadowtls_stack "$port" "$inner_port" || return 1
        public_svc=shadowtls-snell
    elif [ "$proto" = hy2 ]; then
        hop=$(state_get "$key" hop 2>/dev/null || true)
        if [ "${hop:-0}" -ge 3 ] 2>/dev/null && [ "${3:-}" != pd-hy2-hop ]; then
            verify_hy2_hop "$port" "$hop" || return 1
        else
            verify_port "$port" "$svc" udp || return 1
        fi
        public_svc="$svc"
    else
        transport=$(protocol_transport "$proto") || return 1
        verify_port "$port" "$svc" "$transport" || return 1
        public_svc="$svc"
    fi

    transport=$(protocol_transport "$proto") || return 1
    stored_family=$(state_get "$key" listen_family 2>/dev/null || true)
    [ -z "$stored_family" ] || PD_EFFECTIVE_LISTEN_FAMILY="$stored_family"
    [ -n "${PD_EFFECTIVE_LISTEN_FAMILY:-}" ] || PD_EFFECTIVE_LISTEN_FAMILY=auto
    verify_and_record_listen_families "$key" "$port" "$transport" "$public_svc" "${2:-}"
}

save_iptables() {
    local tmp
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null || { err "持久化 iptables 规则失败"; return 1; }
    elif [ -d /etc/iptables ]; then
        tmp=$(mktemp /etc/iptables/.rules.v4.XXXXXX) || return 1
        if ! iptables-save > "$tmp" || ! mv -f "$tmp" /etc/iptables/rules.v4; then
            rm -f "$tmp"; err "写入 IPv4 防火墙持久化文件失败"; return 1
        fi
        if command -v ip6tables-save >/dev/null 2>&1; then
            tmp=$(mktemp /etc/iptables/.rules.v6.XXXXXX) || return 1
            if ! ip6tables-save > "$tmp" || ! mv -f "$tmp" /etc/iptables/rules.v6; then
                rm -f "$tmp"; err "写入 IPv6 防火墙持久化文件失败"; return 1
            fi
        fi
    fi
}

firewall_spec() {
    [ "$1" = "$2" ] && printf '%s' "$1" || printf '%s:%s' "$1" "$2"
}

ufw_rule_exists() {
    local rule="$1"
    ufw show added 2>/dev/null | grep -Fqx "ufw allow $rule"
}

firewall_add() {
    local key="$1" start="$2" end="$3" transport="$4" spec owned="" backend="none"
    validate_port "$start" "防火墙起始端口"
    validate_port "$end" "防火墙结束端口"
    [ "$end" -ge "$start" ] || { err "防火墙端口范围无效: $start-$end"; return 1; }
    case "$transport" in tcp|udp) ;; *) err "未知传输层: $transport"; return 1 ;; esac
    spec=$(firewall_spec "$start" "$end")
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
        backend=ufw
        if ! ufw_rule_exists "${spec}/${transport}"; then
            ufw allow "${spec}/${transport}" >/dev/null || { err "添加 ufw 规则 ${spec}/${transport} 失败"; return 1; }
            owned=ufw
        fi
    elif command -v iptables >/dev/null 2>&1; then
        backend=iptables
        if ! iptables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1; then
            iptables -I INPUT -p "$transport" --dport "$spec" -j ACCEPT || { err "添加 iptables 规则失败"; return 1; }
            owned=iptables4
        fi
        if command -v ip6tables >/dev/null 2>&1 && ! ip6tables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1; then
            if ! ip6tables -I INPUT -p "$transport" --dport "$spec" -j ACCEPT; then
                [ "$owned" = iptables4 ] && iptables -D INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1
                err "添加 ip6tables 规则失败"; return 1
            fi
            owned="${owned:+$owned,}iptables6"
        fi
        if [ -n "$owned" ] && ! save_iptables; then
            [[ ",$owned," == *,iptables6,* ]] && ip6tables -D INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1
            [[ ",$owned," == *,iptables4,* ]] && iptables -D INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1
            return 1
        fi
    else
        warn "未检测到活动的 ufw/iptables，请确认云防火墙已放行 ${spec}/${transport}"
    fi
    # 单字段先原子记录待提交所有权；后续任一状态字段失败时，事务仍能精确撤销规则。
    if ! state_set "$key" fw_pending "${backend},${spec},${transport},${owned}" \
        || ! state_set "$key" fw_backend "$backend" \
        || ! state_set "$key" fw_spec "$spec" \
        || ! state_set "$key" fw_proto "$transport" \
        || ! state_set "$key" fw_owned "$owned" \
        || ! state_set "$key" fw_pending ""; then
        local cleanup_rc=0
        [ "$owned" != ufw ] || ufw delete allow "${spec}/${transport}" >/dev/null || cleanup_rc=1
        if [[ ",$owned," == *,iptables6,* ]]; then ip6tables -D INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null || cleanup_rc=1; fi
        if [[ ",$owned," == *,iptables4,* ]]; then iptables -D INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null || cleanup_rc=1; fi
        if [[ "$owned" == *iptables* ]]; then save_iptables || cleanup_rc=1; fi
        [ "$cleanup_rc" -eq 0 ] || err "撤销新增防火墙规则失败，事务将再次清理"
        err "记录防火墙规则所有权失败"
        return 1
    fi
}

firewall_remove_owned() {
    local key="$1" backend spec transport owned pending rc=0
    backend=$(state_get "$key" fw_backend) || return 1
    spec=$(state_get "$key" fw_spec) || return 1
    transport=$(state_get "$key" fw_proto) || return 1
    owned=$(state_get "$key" fw_owned) || return 1
    pending=$(state_get "$key" fw_pending) || return 1
    if [ -n "$pending" ]; then
        IFS=, read -r backend spec transport owned <<< "$pending"
    fi
    if [ -z "$owned" ]; then
        [ -n "$backend" ] || {
            err "旧状态缺少防火墙所有权记录，拒绝猜测或静默遗留规则"
            return 1
        }
        return 0
    fi
    case "$backend" in
        ufw)
            [ "$owned" = ufw ] || { err "ufw 所有权记录无效"; return 1; }
            command -v ufw >/dev/null 2>&1 || { err "缺少 ufw，无法删除已记录规则"; return 1; }
            if ufw_rule_exists "${spec}/${transport}"; then
                ufw delete allow "${spec}/${transport}" >/dev/null || rc=1
            fi ;;
        iptables)
            command -v iptables >/dev/null 2>&1 || { err "缺少 iptables，无法删除已记录规则"; return 1; }
            if [[ ",$owned," == *,iptables6,* ]] && ! command -v ip6tables >/dev/null 2>&1; then
                err "缺少 ip6tables，无法删除已记录 IPv6 规则"; return 1
            fi
            if [[ ",$owned," == *,iptables4,* ]] && iptables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1; then
                iptables -D INPUT -p "$transport" --dport "$spec" -j ACCEPT || rc=1
            fi
            if [[ ",$owned," == *,iptables6,* ]] && command -v ip6tables >/dev/null 2>&1 \
                && ip6tables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1; then
                ip6tables -D INPUT -p "$transport" --dport "$spec" -j ACCEPT || rc=1
            fi
            [ "$rc" -ne 0 ] || save_iptables || rc=1 ;;
        *) err "未知防火墙后端所有权记录: $backend"; return 1 ;;
    esac
    [ "$rc" -eq 0 ] || { err "删除本脚本创建的防火墙规则 ${spec}/${transport} 失败"; return 1; }
    state_set "$key" fw_owned "" || return 1
    state_set "$key" fw_pending ""
}

firewall_restore_owned() {
    local key="$1" backend spec transport owned rc=0
    backend=$(state_get "$key" fw_backend) || return 1
    owned=$(state_get "$key" fw_owned) || return 1
    [ -n "$owned" ] || return 0
    spec=$(state_get "$key" fw_spec) || return 1
    transport=$(state_get "$key" fw_proto) || return 1
    case "$backend" in
        ufw)
            [ "$owned" = ufw ] || return 1
            command -v ufw >/dev/null 2>&1 || return 1
            if ! ufw_rule_exists "${spec}/${transport}"; then
                ufw allow "${spec}/${transport}" >/dev/null || rc=1
            fi ;;
        iptables)
            command -v iptables >/dev/null 2>&1 || return 1
            if [[ ",$owned," == *,iptables6,* ]] && ! command -v ip6tables >/dev/null 2>&1; then return 1; fi
            if [[ ",$owned," == *,iptables4,* ]] && ! iptables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1; then
                iptables -I INPUT -p "$transport" --dport "$spec" -j ACCEPT || rc=1
            fi
            if [[ ",$owned," == *,iptables6,* ]] && ! ip6tables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1; then
                ip6tables -I INPUT -p "$transport" --dport "$spec" -j ACCEPT || rc=1
            fi
            [ "$rc" -ne 0 ] || save_iptables || rc=1 ;;
        *) return 1 ;;
    esac
    [ "$rc" -eq 0 ] || { err "恢复防火墙规则 ${spec}/${transport} 失败"; return 1; }
}

# 兼容旧内部调用；没有所有权记录时绝不猜测并删除用户规则。
add_firewall() { firewall_add "${2:-legacy}" "$1" "$1" "${3:-tcp}"; }
add_firewall_range() { firewall_add "${3:-legacy}" "$1" "$2" "${4:-tcp}"; }
del_firewall() { firewall_remove_owned "${2:-legacy}"; }
del_firewall_range() { firewall_remove_owned "${3:-legacy}"; }

install_deps() {
    local proto="${1:-}"
    local missing=""
    if [ "$proto" = "hy2" ] && [ -n "${PD_OPT_HY2_HOP_RANGE:-}" ]; then
        validate_hy2_hop
    fi
    command -v curl >/dev/null 2>&1 || missing="$missing curl"
    [ -f /etc/ssl/certs/ca-certificates.crt ] || missing="$missing ca-certificates"
    command -v openssl >/dev/null 2>&1 || missing="$missing openssl"
    command -v ss >/dev/null 2>&1 || missing="$missing iproute2"
    if [ "$proto" = vless ]; then
        command -v jq >/dev/null 2>&1 || missing="$missing jq"
    fi
    case "$proto" in
        snell|vless) command -v unzip >/dev/null 2>&1 || missing="$missing unzip" ;;
        anytls)
            if [ "${PD_OPT_ANYTLS_BACKEND:-sing-box}" = "anytls-go" ]; then
                command -v unzip >/dev/null 2>&1 || missing="$missing unzip"
            else
                command -v tar >/dev/null 2>&1 || missing="$missing tar"
            fi ;;
    esac
    if [ "$proto" = "hy2" ] && [ "${PD_OPT_HY2_HOP:-0}" -ge 3 ] 2>/dev/null; then
        command -v nft >/dev/null 2>&1 || missing="$missing nftables"
    fi
    [ -z "$missing" ] && return 0
    info "安装依赖: $missing"
    apt-get update -qq || die "apt-get update 失败，请检查网络"
    apt-get install -y -qq $missing >/dev/null || die "依赖安装失败"
}

install_qrencode() {
    if command -v qrencode >/dev/null 2>&1; then
        return 0
    fi
    if [ "$PD_OPT_INSTALL_QR" != "1" ]; then
        return 0
    fi
    info "安装 qrencode..."
    apt-get update -qq 2>/dev/null || true
    apt-get install -y -qq qrencode >/dev/null 2>&1 || warn "qrencode 安装失败，跳过二维码生成"
    return 0
}

gen_qr() {
    command -v qrencode >/dev/null 2>&1 || return 0
    echo "$1" | qrencode -t ANSIUTF8 -m 1 -s 1 -r /dev/stdin 2>/dev/null || true
    return 0
}

# ============================================================
# 状态管理（纯 bash flat file，零外部依赖）
# 格式: <key> port=<port> status=<installed|uninstalled> version=<ver>
# ============================================================

state_get() {
    local key="$1" field="$2"
    [ ! -L "$STATE_FILE" ] || { err "拒绝读取符号链接状态文件: $STATE_FILE"; return 1; }
    [ -f "$STATE_FILE" ] || { echo ""; return; }
    local line
    line=$(awk -v key="$key" '$1 == key { print; exit }' "$STATE_FILE") || return 1
    [ -n "$line" ] || { echo ""; return; }
    echo "$line" | state_field_from_line "$field" || echo ""
}

state_get_from_file() {
    local file="$1" key="$2" field="$3" line
    [ -f "$file" ] || { echo ""; return 0; }
    line=$(awk -v key="$key" '$1 == key { print; exit }' "$file") || return 1
    [ -n "$line" ] || { echo ""; return 0; }
    printf '%s\n' "$line" | state_field_from_line "$field"
}

state_set() {
    local key="$1" field="$2" value="$3"
    state_path_prepare || return 1
    local line="" tmp
    [ -f "$STATE_FILE" ] && line=$(awk -v key="$key" '$1 == key { print; exit }' "$STATE_FILE")
    if echo "$line" | grep -q "${field}="; then
        line=$(echo "$line" | awk -v f="$field" -v v="$value" '{ for (i=1; i<=NF; i++) if ($i ~ "^" f "=") $i=f "=" v; print }')
    else
        if [ -n "$line" ]; then
            line="${line} ${field}=${value}"
        else
            line="${key} ${field}=${value}"
        fi
    fi
    line=$(echo "$line" | sed 's/^ *//;s/ *$//')
    tmp=$(mktemp "$BASE_DIR/.state.XXXXXX") || { err "创建状态临时文件失败"; return 1; }
    chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
    if [ -f "$STATE_FILE" ]; then
        awk -v key="$key" '$1 != key { print }' "$STATE_FILE" > "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    printf '%s\n' "$line" >> "$tmp" || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$STATE_FILE" || { rm -f "$tmp"; err "原子更新状态文件失败"; return 1; }
    chmod 600 "$STATE_FILE" || return 1
    [ "$(id -u)" != 0 ] || chown root:root "$STATE_FILE" || return 1
}

state_set_fields() {
    local key="$1" line="" tmp assignment field value
    shift
    [ "$#" -gt 0 ] || return 1
    state_path_prepare || return 1
    [ -f "$STATE_FILE" ] && line=$(awk -v key="$key" '$1 == key { print; exit }' "$STATE_FILE")
    for assignment in "$@"; do
        field=${assignment%%=*}
        value=${assignment#*=}
        [[ "$field" =~ ^[A-Za-z0-9_]+$ ]] && [[ "$value" != *[[:space:]]* ]] \
            || { err "状态字段格式无效: $assignment"; return 1; }
        if printf '%s\n' "$line" | tr ' ' '\n' | grep -q "^${field}="; then
            line=$(printf '%s\n' "$line" | awk -v f="$field" -v v="$value" \
                '{ for (i=1; i<=NF; i++) if ($i ~ "^" f "=") $i=f "=" v; print }') || return 1
        elif [ -n "$line" ]; then
            line="$line $field=$value"
        else
            line="$key $field=$value"
        fi
    done
    line=$(printf '%s\n' "$line" | sed 's/^ *//;s/ *$//')
    tmp=$(mktemp "$BASE_DIR/.state.XXXXXX") || { err "创建状态临时文件失败"; return 1; }
    chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
    if [ "$(id -u)" = 0 ]; then
        chown root:root "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    if [ -f "$STATE_FILE" ]; then
        awk -v key="$key" '$1 != key { print }' "$STATE_FILE" > "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    printf '%s\n' "$line" >> "$tmp" || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$STATE_FILE" || { rm -f "$tmp"; err "原子更新状态文件失败"; return 1; }
}

state_del() {
    local key="$1"
    state_path_prepare || return 1
    [ -f "$STATE_FILE" ] || return 0
    local tmp
    tmp=$(mktemp "$BASE_DIR/.state.XXXXXX") || { err "创建状态临时文件失败"; return 1; }
    chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
    awk -v key="$key" '$1 != key { print }' "$STATE_FILE" > "$tmp" || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$STATE_FILE" || { rm -f "$tmp"; err "原子更新状态文件失败"; return 1; }
    chmod 600 "$STATE_FILE" || return 1
    [ "$(id -u)" != 0 ] || chown root:root "$STATE_FILE" || return 1
}

state_path_prepare() {
    assert_base_dir_safe || return 1
    [ ! -L "$BASE_DIR" ] || { err "拒绝使用符号链接状态目录: $BASE_DIR"; return 1; }
    mkdir -p "$BASE_DIR" || { err "无法创建状态目录: $BASE_DIR"; return 1; }
    chmod 755 "$BASE_DIR" || return 1
    [ "$(id -u)" != 0 ] || chown root:root "$BASE_DIR" || return 1
    if [ -f "$STATE_FILE" ] && [ ! -L "$STATE_FILE" ]; then
        chmod 600 "$STATE_FILE" || return 1
        [ "$(id -u)" != 0 ] || chown root:root "$STATE_FILE" || return 1
    fi
    [ ! -L "$STATE_FILE" ] || { err "拒绝写入符号链接状态文件: $STATE_FILE"; return 1; }
    [ ! -e "$STATE_FILE" ] || [ -f "$STATE_FILE" ] || { err "状态路径不是普通文件: $STATE_FILE"; return 1; }
}

assert_base_dir_safe() {
    [ ! -L "$BASE_DIR" ] || { err "拒绝使用符号链接 PD 目录: $BASE_DIR"; return 1; }
    [ ! -L "$STATE_FILE" ] || { err "拒绝使用符号链接状态文件: $STATE_FILE"; return 1; }
    [ ! -e "$STATE_FILE" ] || [ -f "$STATE_FILE" ] || { err "状态路径不是普通文件: $STATE_FILE"; return 1; }
    [ -d "$BASE_DIR" ] || return 0
    [ -f "$STATE_FILE" ] || [ -f "$BASE_DIR/.pd-proxy-owned" ] \
        || { [ -f "$BASE_DIR/install.sh" ] && grep -q '^VERSION=' "$BASE_DIR/install.sh" 2>/dev/null; } \
        || ! find "$BASE_DIR" -mindepth 1 -maxdepth 1 -print -quit | grep -q . \
        || { err "发现状态文件外的非空同名目录，拒绝覆盖: $BASE_DIR"; return 1; }
}

state_installed() {
    local key="$1"
    local s
    s=$(state_get "$key" "status")
    [ "$s" = "installed" ] && return 0 || return 1
}

get_all_ports() {
    if [ -f "$STATE_FILE" ]; then
        awk '
            {
                port=""; hop=1; status=""
                for (i=2; i<=NF; i++) {
                    split($i, kv, "=")
                    if (kv[1] == "port") port=kv[2]
                    else if (kv[1] == "hop") hop=kv[2]
                    else if (kv[1] == "status") status=kv[2]
                }
                if (status != "installed" || port == "") next
                if (hop !~ /^[0-9]+$/ || hop < 1) hop=1
                for (p=port; p<port+hop; p++) print p
            }
        ' "$STATE_FILE"
    fi
    if declare -F forward_rules_file >/dev/null 2>&1 && [ -f "$(forward_rules_file)" ]; then
        awk -F'|' 'NF && $4 ~ /^[0-9]+(-[0-9]+)?$/ { n=split($4,a,"-"); if(a[1]>=1 && a[n]<=65535) for(i=a[1]+0;i<=a[n];i++) print i }' "$(forward_rules_file)"
    fi
}

state_port_range_conflict() {
    local start="$1" end="$2" exclude_key="${3:-}"
    if [ -f "$STATE_FILE" ] && awk -v start="$start" -v end="$end" -v exclude="$exclude_key" '
        {
            key=$1; port=""; hop=1; status=""
            for (i=2; i<=NF; i++) {
                split($i, kv, "=")
                if (kv[1] == "port") port=kv[2]
                else if (kv[1] == "hop") hop=kv[2]
                else if (kv[1] == "status") status=kv[2]
            }
            if (key == exclude || status != "installed" || port == "") next
            if (hop !~ /^[0-9]+$/ || hop < 1) hop=1
            other_start=port + 0
            other_end=other_start + hop - 1
            if (start <= other_end && end >= other_start) found=1
        }
        END { exit found ? 0 : 1 }
    ' "$STATE_FILE"; then
        return 0
    fi
    if [ "${4:-}" != protocols ] && declare -F forward_port_range_conflict >/dev/null 2>&1 \
        && forward_port_range_conflict "$start" "$end" "$exclude_key"; then
        return 0
    fi
    return 1
}

# ============================================================
# 协议注册表（数据驱动核心 — 新增协议只需加一块定义）
# ============================================================

# 协议元数据: key, name, dir, bin, service, disk_mb
declare -A PROTO=()

register_protocols() {
    # ---- Snell v4/v5/v6 ----
    PROTO[snell_key]="snell"
    PROTO[snell_name]="Snell"
    PROTO[snell_dir]="/opt/snell"
    PROTO[snell_bin]="/opt/snell/snell-server"
    PROTO[snell_service]="snell"
    PROTO[snell_disk]="20"

    # ShadowTLS 共用 Snell 的安装记录，独立升级时只备份其自身目录和 unit。
    PROTO[shadowtls_key]="snell"
    PROTO[shadowtls_name]="ShadowTLS"
    PROTO[shadowtls_dir]="/opt/shadowtls"
    PROTO[shadowtls_bin]="/opt/shadowtls/shadow-tls"
    PROTO[shadowtls_service]="shadowtls-snell"
    PROTO[shadowtls_disk]="20"

    # ---- Hysteria2 ----
    PROTO[hy2_key]="hy2"
    PROTO[hy2_name]="Hysteria2"
    PROTO[hy2_dir]="/opt/hysteria2"
    PROTO[hy2_bin]="/opt/hysteria2/hysteria"
    PROTO[hy2_service]="hysteria2"
    PROTO[hy2_disk]="30"

    # ---- VLESS Reality ----
    PROTO[vless_key]="vless"
    PROTO[vless_name]="VLESS Reality"
    PROTO[vless_dir]="/opt/xray"
    PROTO[vless_bin]="/opt/xray/xray"
    PROTO[vless_service]="xray"
    PROTO[vless_disk]="60"

    # ---- AnyTLS ----
    PROTO[anytls_key]="anytls"
    PROTO[anytls_name]="AnyTLS"
    PROTO[anytls_dir]="/opt/anytls"
    PROTO[anytls_bin]="/opt/anytls/sing-box"
    PROTO[anytls_service]="anytls"
    PROTO[anytls_disk]="20"
}

# 获取协议元数据
pkey()   { echo "${PROTO[${1}_key]}"; }
pname()  { echo "${PROTO[${1}_name]}"; }
pdir()   { echo "${PROTO[${1}_dir]}"; }
pbin()   {
    if [ "${1:-}" = anytls ] && declare -F anytls_bin_path >/dev/null 2>&1; then
        anytls_bin_path
        return
    fi
    echo "${PROTO[${1}_bin]}"
}
psvc()   { echo "${PROTO[${1}_service]}"; }
pdisk()  { echo "${PROTO[${1}_disk]}"; }

ALL_PROTOS="snell hy2 vless anytls"

# 协议名归一化（别名 → 标准名）
resolve_proto() {
    case "${1}" in
        hy2|hysteria2) echo "hy2" ;;
        vless|xray)     echo "vless" ;;
        snell|anytls)   echo "${1}" ;;
        *)              return 1 ;;
    esac
}

unit_is_pd_owned() {
    local unit="$1"
    [ -f "$unit" ] && [ ! -L "$unit" ] && grep -q '^Description=PD-proxy:' "$unit"
}

assert_unit_name_available() {
    local svc="$1" candidate
    for candidate in "$SYSTEMD_DIR/${svc}.service" "/lib/systemd/system/${svc}.service" "/usr/lib/systemd/system/${svc}.service"; do
        [ ! -e "$candidate" ] && [ ! -L "$candidate" ] || {
            err "发现状态文件外的同名 unit，拒绝覆盖: $candidate"
            return 1
        }
    done
}

assert_install_target_available() {
    local proto="$1" dir unit
    dir=$(pdir "$proto")
    unit="$SYSTEMD_DIR/$(psvc "$proto").service"
    [ ! -e "$dir" ] && [ ! -L "$dir" ] || { err "发现状态文件外的同名目录，拒绝覆盖: $dir"; return 1; }
    assert_unit_name_available "$(psvc "$proto")" || return 1
    if [ "$proto" = snell ]; then
        [ ! -e /opt/shadowtls ] && [ ! -L /opt/shadowtls ] || { err "发现状态文件外的 /opt/shadowtls，拒绝覆盖"; return 1; }
        assert_unit_name_available shadowtls-snell || return 1
    fi
    if [ "$proto" = hy2 ] && [ "${PD_OPT_HY2_HOP:-0}" -ge 3 ] 2>/dev/null; then
        assert_unit_name_available pd-hy2-hop || return 1
        if command -v nft >/dev/null 2>&1; then
            local tables
            tables=$(nft list tables 2>/dev/null) || { err "无法检查 HY2 跳跃表"; return 1; }
            if grep -Fxq 'table inet pd_hy2_hop' <<< "$tables"; then
                err "发现所有权未知的 nft table inet pd_hy2_hop，拒绝覆盖"
                return 1
            fi
        fi
    fi
}

assert_owned_resources_safe() {
    local proto="$1" dir unit candidate svc
    dir=$(pdir "$proto")
    svc=$(psvc "$proto")
    unit="$SYSTEMD_DIR/${svc}.service"
    [ ! -L "$dir" ] || { err "协议目录已变为符号链接，拒绝操作: $dir"; return 1; }
    if [ -e "$dir" ] && [ ! -f "$dir/.pd-proxy-owned" ]; then
        if state_installed "$(pkey "$proto")" && unit_is_pd_owned "$unit" && [ -x "$(pbin "$proto")" ]; then
            warn "迁移旧版 $(pname "$proto") 资源所有权标记"
            printf '%s\n' "PD-proxy owned resource" | atomic_write_file "$dir/.pd-proxy-owned" 600 || return 1
        else
            err "协议目录缺少 PD-proxy 所有权标记，拒绝操作: $dir"
            return 1
        fi
    fi
    [ ! -L "$unit" ] || { err "unit 已变为符号链接，拒绝操作: $unit"; return 1; }
    [ ! -e "$unit" ] || unit_is_pd_owned "$unit" || { err "unit 所有权不再属于 PD-proxy: $unit"; return 1; }
    for candidate in "/lib/systemd/system/${svc}.service" "/usr/lib/systemd/system/${svc}.service"; do
        [ ! -e "$candidate" ] && [ ! -L "$candidate" ] || {
            err "发现后来出现的同名系统 unit，拒绝继续以免覆盖: $candidate"
            return 1
        }
    done
    [ "$proto" != hy2 ] || hy2_hop_preflight || return 1
    if [ "$proto" = snell ] && { [ -e /opt/shadowtls ] || [ -L /opt/shadowtls ] \
        || [ -e "$SYSTEMD_DIR/shadowtls-snell.service" ] || [ -L "$SYSTEMD_DIR/shadowtls-snell.service" ]; }; then
        [ ! -L /opt/shadowtls ] || { err "ShadowTLS 目录已变为符号链接"; return 1; }
        unit_is_pd_owned "$SYSTEMD_DIR/shadowtls-snell.service" \
            || { err "ShadowTLS unit 所有权无法确认"; return 1; }
        if [ -d /opt/shadowtls ] && [ ! -f /opt/shadowtls/.pd-proxy-owned ] \
            && state_installed snell && [ -x /opt/shadowtls/shadow-tls ]; then
            warn "迁移旧版 ShadowTLS 资源所有权标记"
            printf '%s\n' "PD-proxy owned resource" | atomic_write_file /opt/shadowtls/.pd-proxy-owned 600 || return 1
        fi
        [ -d /opt/shadowtls ] && [ -f /opt/shadowtls/.pd-proxy-owned ] \
            || { err "ShadowTLS 目录所有权无法确认"; return 1; }
    fi
}

# 在管理目录预留私有备份，回滚失败时无需再复制（磁盘可能已满）。
make_recovery_dir() {
    local recovery
    assert_base_dir_safe || return 1
    recovery=$(mktemp -d "$BASE_DIR/.recovery-XXXXXX") || { err "无法创建恢复目录，已停止"; return 1; }
    _PD_TMPFILES+=("$recovery")
    chmod 700 "$recovery" || return 1
    printf -v "$1" '%s' "$recovery"
}

retain_recovery() {
    local path="$1" i
    for ((i=0; i<${#_PD_TMPFILES[@]}; i++)); do
        if [ "${_PD_TMPFILES[$i]}" = "$path" ]; then _PD_TMPFILES[$i]=""; fi
    done
    err "回滚不完整，已保留备份于 $path"
    err "请暂停变更，运行 sudo pd --doctor，核对备份和原服务状态后再恢复。请勿分享备份内容。"
}

_PD_TXN_DIR=""
_PD_TXN_PROTO=""
transaction_begin() {
    local proto="$1" dir svc path label active enabled
    local -a tx_services=()
    [ -z "$_PD_TXN_DIR" ] || { err "不支持嵌套事务"; return 1; }
    assert_owned_resources_safe "$proto" || return 1
    make_recovery_dir _PD_TXN_DIR || return 1
    _PD_TXN_PROTO="$proto"
    dir=$(pdir "$proto"); svc=$(psvc "$proto")
    mkdir -p "$_PD_TXN_DIR/items" || return 1
    : > "$_PD_TXN_DIR/manifest" || return 1
    for label in proto_dir shadow_dir proto_unit shadow_unit hop_unit; do
        path=""
        case "$label" in
            proto_dir) path="$dir" ;;
            shadow_dir) [ "$proto" = snell ] && path=$(pdir shadowtls) ;;
            proto_unit) path="$SYSTEMD_DIR/${svc}.service" ;;
            shadow_unit) [ "$proto" = snell ] && path="$SYSTEMD_DIR/shadowtls-snell.service" ;;
            hop_unit) [ "$proto" = hy2 ] && path="$SYSTEMD_DIR/pd-hy2-hop.service" ;;
        esac
        [ -n "$path" ] || continue
        if [ -e "$path" ] || [ -L "$path" ]; then
            [ ! -L "$path" ] || { err "事务拒绝备份符号链接: $path"; return 1; }
            cp -a "$path" "$_PD_TXN_DIR/items/$label" || { err "事务备份失败: $path"; return 1; }
            printf '%s\t%s\n' "$label" "$path" >> "$_PD_TXN_DIR/manifest" || return 1
        else
            printf '%s\t%s\n' - "$path" >> "$_PD_TXN_DIR/manifest" || return 1
        fi
    done
    if [ -f "$STATE_FILE" ]; then
        cp -p "$STATE_FILE" "$_PD_TXN_DIR/state" || { err "状态备份失败，已停止"; return 1; }
    else
        : > "$_PD_TXN_DIR/no-state" || return 1
    fi
    : > "$_PD_TXN_DIR/services" || return 1
    tx_services=("$(psvc "$proto")")
    [ "$proto" = snell ] && tx_services+=(shadowtls-snell)
    [ "$proto" = hy2 ] && tx_services+=(pd-hy2-hop)
    for svc in "${tx_services[@]}"; do
        active=0; enabled=0
        systemctl is-active --quiet "$svc" 2>/dev/null && active=1
        systemctl is-enabled --quiet "$svc" 2>/dev/null && enabled=1
        printf '%s %s %s\n' "$svc" "$active" "$enabled" >> "$_PD_TXN_DIR/services" || return 1
    done
}

transaction_restore_state() {
    local tmp
    state_path_prepare || return 1
    if [ -f "$_PD_TXN_DIR/state" ]; then
        tmp=$(mktemp "$BASE_DIR/.state.XXXXXX") || return 1
        cp -p "$_PD_TXN_DIR/state" "$tmp" || { rm -f "$tmp"; return 1; }
        mv -f "$tmp" "$STATE_FILE" || { rm -f "$tmp"; return 1; }
    elif [ -f "$_PD_TXN_DIR/no-state" ]; then
        rm -f "$STATE_FILE" || return 1
    else
        return 1
    fi
}

transaction_rollback() {
    [ -n "$_PD_TXN_DIR" ] || return 1
    if transaction_restore; then
        info "已恢复事务前状态"
        transaction_commit
    else
        retain_recovery "$_PD_TXN_DIR"
        _PD_TXN_DIR=""; _PD_TXN_PROTO=""
        return 1
    fi
}

transaction_restore() {
    local rc=0 label path original svc active enabled stage i primary verify=0 stopped_aux="" found
    local key cur_fw old_fw cur_owned cur_pending
    local -a tx_services=() tx_paths=() stages=()
    [ -n "$_PD_TXN_DIR" ] || return 1
    if [ "$_PD_TXN_PROTO" = hy2 ] && grep -q '^ExecStop=-' "$SYSTEMD_DIR/pd-hy2-hop.service" 2>/dev/null; then
        hy2_hop_preflight || { err "旧版 HY2 跳跃表验证失败，无法安全停止服务以回滚"; return 1; }
    fi
    err "操作失败，正在恢复事务前状态..."
    # 先将全部旧资源暂存到各自目标所在的文件系统，复制失败不会移除现有文件。
    [ -f "$_PD_TXN_DIR/manifest" ] && [ -s "$_PD_TXN_DIR/services" ] || return 1
    primary=$(psvc "$_PD_TXN_PROTO") || return 1
    tx_paths=("$(pdir "$_PD_TXN_PROTO")" "$SYSTEMD_DIR/$primary.service")
    [ "$_PD_TXN_PROTO" = snell ] && tx_paths+=("$(pdir shadowtls)" "$SYSTEMD_DIR/shadowtls-snell.service")
    [ "$_PD_TXN_PROTO" = hy2 ] && tx_paths+=("$SYSTEMD_DIR/pd-hy2-hop.service")
    for path in "${tx_paths[@]}"; do
        [ ! -L "$path" ] || { err "回滚拒绝覆盖意外符号链接: $path"; return 1; }
        stage=$(mktemp -d "${path}.pd-restore-XXXXXX") || return 1
        _PD_TMPFILES+=("$stage")
        stages+=("$stage")
        found=0
        while IFS=$'\t' read -r label original; do
            [ "$original" = "$path" ] || continue
            [ "$found" = 0 ] || return 1
            found=1
            case "$label" in
                -) continue ;;
                proto_dir|shadow_dir|proto_unit|shadow_unit|hop_unit) ;;
                *) return 1 ;;
            esac
            cp -a "$_PD_TXN_DIR/items/$label" "$stage/restore" || { err "回滚暂存失败: $path"; return 1; }
        done < "$_PD_TXN_DIR/manifest"
        [ "$found" = 1 ] || { err "恢复清单缺少目标路径，已停止"; return 1; }
    done
    key=$(pkey "$_PD_TXN_PROTO")
    cur_owned=$(state_get "$key" fw_owned 2>/dev/null || true)
    cur_pending=$(state_get "$key" fw_pending 2>/dev/null || true)
    cur_fw="$(state_get "$key" fw_backend 2>/dev/null || true)|$(state_get "$key" fw_spec 2>/dev/null || true)|$(state_get "$key" fw_proto 2>/dev/null || true)|${cur_owned}|${cur_pending}"
    old_fw="$(state_get_from_file "$_PD_TXN_DIR/state" "$key" fw_backend)|$(state_get_from_file "$_PD_TXN_DIR/state" "$key" fw_spec)|$(state_get_from_file "$_PD_TXN_DIR/state" "$key" fw_proto)|$(state_get_from_file "$_PD_TXN_DIR/state" "$key" fw_owned)|$(state_get_from_file "$_PD_TXN_DIR/state" "$key" fw_pending)"
    if { [ -n "$cur_owned" ] || [ -n "$cur_pending" ]; } && [ "$cur_fw" != "$old_fw" ]; then
        firewall_remove_owned "$key" || rc=1
    fi
    tx_services=("$(psvc "$_PD_TXN_PROTO")")
    [ "$_PD_TXN_PROTO" = snell ] && tx_services+=(shadowtls-snell)
    [ "$_PD_TXN_PROTO" = hy2 ] && tx_services+=(pd-hy2-hop)
    for svc in "${tx_services[@]}"; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            systemctl stop "$svc" >/dev/null 2>&1 || rc=1
        fi
    done
    for ((i=0; i<${#tx_paths[@]}; i++)); do
        path="${tx_paths[$i]}"; stage="${stages[$i]}"
        [ ! -L "$path" ] || return 1
        if [ -e "$path" ]; then mv "$path" "$stage/current" || return 1; fi
        if [ -e "$stage/restore" ] && ! mv "$stage/restore" "$path"; then
            if [ -e "$stage/current" ]; then mv "$stage/current" "$path" || retain_recovery "$stage"; fi
            return 1
        fi
    done
    if [ "$_PD_TXN_PROTO" != shadowtls ]; then transaction_restore_state || rc=1; fi
    systemctl daemon-reload >/dev/null 2>&1 || rc=1
    if [ "$_PD_TXN_PROTO" = hy2 ] && grep -q '^ExecStop=-' "$SYSTEMD_DIR/pd-hy2-hop.service" 2>/dev/null; then
        hy2_hop_preflight || { err "旧版 HY2 跳跃表验证失败，无法安全恢复服务"; return 1; }
    fi
    if [ "$_PD_TXN_PROTO" != shadowtls ]; then
        firewall_restore_owned "$key" || rc=1
    fi
    while read -r svc active enabled; do
        if [ "$enabled" = 1 ]; then
            systemctl enable "$svc" >/dev/null 2>&1 || rc=1
        elif systemctl is-enabled --quiet "$svc" 2>/dev/null; then
            systemctl disable "$svc" >/dev/null 2>&1 || rc=1
        fi
        if [ "$active" = 1 ]; then
            systemctl start "$svc" >/dev/null 2>&1 || rc=1
        elif systemctl is-active --quiet "$svc" 2>/dev/null; then
            systemctl stop "$svc" >/dev/null 2>&1 || rc=1
        fi
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            [ "$active" = 1 ] || rc=1
        else
            [ "$active" = 0 ] || rc=1
        fi
        if systemctl is-enabled --quiet "$svc" 2>/dev/null; then
            [ "$enabled" = 1 ] || rc=1
        else
            [ "$enabled" = 0 ] || rc=1
        fi
        if [ "$svc" = "$primary" ]; then verify="$active"
        elif [ "$active" = 0 ]; then stopped_aux="$svc"; fi
    done < "$_PD_TXN_DIR/services"
    # 原本停止的服务不得为验证而启动。仅检查监听，不重写恢复后的状态。
    if [ "$verify" = 1 ] && [ "$rc" = 0 ]; then
        ( verify_running_protocol "$key" verify_only "$stopped_aux" ) || rc=1
    fi
    return "$rc"
}

transaction_commit() {
    [ -n "$_PD_TXN_DIR" ] || return 1
    rm -rf -- "$_PD_TXN_DIR" || return 1
    _PD_TXN_DIR=""; _PD_TXN_PROTO=""
}

transaction_discard_unstarted() {
    [ -z "$_PD_TXN_DIR" ] || rm -rf -- "$_PD_TXN_DIR"
    _PD_TXN_DIR=""; _PD_TXN_PROTO=""
}

transaction_run() {
    local rc had_errexit=0 tmp_start=${#_PD_TMPFILES[@]}
    [[ $- == *e* ]] && had_errexit=1
    set +e
    (
        trap 'cleanup_tmpfiles_from "$tmp_start"' EXIT
        set -e
        "$@"
    )
    rc=$?
    if [ "$rc" -ne 0 ]; then
        transaction_rollback || true
        [ "$had_errexit" -eq 0 ] || set -e
        return "$rc"
    fi
    transaction_commit || rc=$?
    [ "$had_errexit" -eq 0 ] || set -e
    return "$rc"
}

# ============================================================
# systemd 辅助
# ============================================================

write_systemd() {
    local svc="$1" bin="$2" args="$3" mode=644 identity="" address_families="AF_INET AF_INET6"
    if [ "$svc" = anytls ]; then
        mode=600
        if declare -F anytls_backend >/dev/null 2>&1 && [ "$(anytls_backend 2>/dev/null || echo anytls-go)" = sing-box ]; then
            # sing-box 稳定模式需要读取证书私钥；保持 root 运行并通过 systemd 沙箱收紧权限。
            identity=$'AmbientCapabilities=CAP_NET_BIND_SERVICE\nCapabilityBoundingSet=CAP_NET_BIND_SERVICE\nPrivateDevices=yes\nProtectKernelTunables=yes\nProtectKernelModules=yes\nProtectControlGroups=yes\nRestrictSUIDSGID=yes'
            address_families="AF_INET AF_INET6 AF_NETLINK"
        else
            identity=$'DynamicUser=yes\nAmbientCapabilities=CAP_NET_BIND_SERVICE\nCapabilityBoundingSet=CAP_NET_BIND_SERVICE\nPrivateDevices=yes\nProtectKernelTunables=yes\nProtectKernelModules=yes\nProtectControlGroups=yes\nRestrictSUIDSGID=yes'
        fi
    fi
    atomic_write_file "$SYSTEMD_DIR/${svc}.service" "$mode" <<EOF
[Unit]
Description=PD-proxy: ${svc}
After=network.target

[Service]
Type=simple
${identity}
ExecStart=${bin} ${args}
Restart=always
RestartSec=5
LimitNOFILE=32768
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
RestrictAddressFamilies=${address_families}
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF
}

register_and_start() {
    local svc="$1"
    systemctl daemon-reload
    systemctl enable "$svc" >/dev/null || die "systemctl enable $svc 失败"
    systemctl restart "$svc" || die "启动 $svc 失败: journalctl -u $svc -n 20"
}

# ============================================================
# 输出模板
# ============================================================

output_header() {
    echo ""
    echo -e "${BOLD}══════════════════════════════${RESET}"
    echo -e "${BOLD}  $1${RESET}"
    echo -e "${BOLD}══════════════════════════════${RESET}"
    echo -e "端口:   ${GREEN}$2${RESET}"
}

output_footer() { echo -e "${BOLD}══════════════════════════════${RESET}"; }

# ============================================================
# 协议实现
# ============================================================

# ---- Snell v4/v5/v6 ----
snell_validate_major() {
    case "$1" in
        4|5|6) return 0 ;;
        *) err "Snell协议版本仅支持4、5、6，当前: $1"; return 1 ;;
    esac
}

snell_version_major() {
    local version="$1"
    local major="${version#v}"
    major="${major%%.*}"
    snell_validate_major "$major" || return 1
    printf '%s\n' "$major"
}

snell_installed_major() {
    local major version
    major=$(state_get snell snell_major 2>/dev/null || true)
    if snell_validate_major "$major" 2>/dev/null; then
        printf '%s\n' "$major"
        return 0
    fi
    version=$(state_get snell version 2>/dev/null || true)
    if [ -n "$version" ]; then
        snell_version_major "$version" && return 0
    fi
    # 兼容旧状态：历史ShadowTLS安装固定为v4，普通Snell固定为v5。
    [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && printf '4\n' || printf '5\n'
}

snell_get_version() {
    local major="${1:-${PD_OPT_SNELL_MAJOR:-5}}" v cache_file mode="${2:-install}"
    snell_validate_major "$major" || return 1
    cache_file="$BASE_DIR/.snell-version-${major}-${ARCH}"
    [ "$mode" = check ] || mkdir -p "$BASE_DIR"
    if [ -n "${PD_SNELL_VERSION:-}" ]; then
        [[ "$PD_SNELL_VERSION" =~ ^v${major}\.[0-9]+\.[0-9]+[a-z0-9]*$ ]] \
            || die "PD_SNELL_VERSION与所选Snell v${major}不匹配"
        echo "$PD_SNELL_VERSION"
        return 0
    fi
    # 官方Markdown/知识库为权威来源：优先解析真实下载资产，避免“v6.0.0 Beta”标题误判为不存在的稳定版。
    local manual=""
    manual=$(snell_manual_html)
    if [ -n "$manual" ]; then
        v=$(printf '%s\n' "$manual" \
            | sed -n "s#.*snell-server-\(v${major}\.[0-9][0-9]*\.[0-9][0-9]*[a-z0-9]*\)-linux-.*#\1#p" \
            | { [ "$major" = 6 ] && cat || grep -E "^v${major}\.[0-9]+\.[0-9]+$"; } \
            | snell_version_sort | sed -n '1p' || true)
        if [ -z "$v" ]; then
            v=$(printf '%s\n' "$manual" \
                | sed -n "s/^### v\(${major}\.[0-9][0-9]*\.[0-9][0-9]*[a-z0-9]*\).*/v\1/p" \
                | { [ "$major" = 6 ] && cat || grep -E "^v${major}\.[0-9]+\.[0-9]+$"; } \
                | snell_version_sort | sed -n '1p' || true)
        fi
    fi
    # 更新检查既不写入缓存，也不把旧缓存或探测到的可下载版本当成最新版。
    if [ "$mode" = check ]; then
        [ -n "$v" ] || { err "无法确认 Snell v$major 的官方版本"; return 1; }
        local label
        label=$(awk -v version="$v" '
            /^#+ / && $2 == version {
                if (tolower($0) ~ /beta/) print "Beta"
                else if (tolower($0) ~ /(^|[^a-z])rc([0-9]*)([^a-z]|$)|release candidate/) print "RC"
                else if (tolower($0) ~ /stable|final|正式版/) print "正式版"
                exit
            }
        ' <<< "$manual")
        printf '%s%s\n' "$v" "${label:+ $label}"
        return 0
    fi
    if [ -n "$v" ]; then
        printf '%s\n' "$v" | atomic_write_file "$cache_file" 600
        echo "$v"
        return 0
    fi
    if [ "${PD_STRICT_LATEST:-0}" = 1 ]; then
        err "$(snell_strict_latest_msg "$major")"
        return 1
    fi
    warn "无法快速读取Snell官方文档，改用下载源探测Snell v${major}可用版本" >&2
    v=$(snell_probe_latest "$major" || true)
    if [ -n "$v" ]; then
        printf '%s\n' "$v" | atomic_write_file "$cache_file" 600
        echo "$v"
        return 0
    fi
    if snell_cache_get "$major" "$cache_file" >/dev/null 2>&1; then
        warn "下载源探测失败，使用上次成功缓存版本" >&2
        snell_cache_get "$major" "$cache_file"
        return 0
    fi
    err "$(snell_manual_fail_msg "$major")"
    return 1
}

# 暂存与安装共用下载和校验流程。仅把通过校验的文件交给调用者；
# 子 Shell 中即使下载助手调用 die，也只清理这一次下载的临时文件。
stage_protocol_binary() (
    local proto="$1" ver="$2" dest="$3" work tmp_start=${#_PD_TMPFILES[@]}
    [ -n "$dest" ] && [ ! -e "$dest" ] && [ ! -L "$dest" ] || {
        err "升级暂存路径无效或已存在"
        return 1
    }
    require_version "$ver" "$proto"
    trap "cleanup_tmpfiles_from $tmp_start" EXIT
    mktemp_dir_pd work
    case "$proto" in
        snell|hy2|vless|shadowtls) "${proto}_download" "$ver" "$work/candidate" || return 1 ;;
        anytls) anytls_download "$ver" "$work/candidate" "${4:-}" || return 1 ;;
        *) err "不支持的升级组件"; return 1 ;;
    esac
    [ -f "$work/candidate" ] && [ ! -L "$work/candidate" ] && [ -x "$work/candidate" ] || return 1
    mv "$work/candidate" "$dest"
)

snell_download() {
    local ver="$1" major target="${2:-$(pbin snell)}"
    major=$(snell_version_major "$ver") || return 1
    require_version "$ver" "Snell v${major}"
    if [ "$major" = 6 ]; then
        case "$(snell_arch)" in
            amd64|i386|aarch64) ;;
            *) die "Snell v6不支持当前架构: $(snell_arch)" ;;
        esac
    fi
    local url="https://dl.nssurge.com/snell/snell-server-${ver}-linux-$(snell_arch).zip"
    step "下载 Snell v${major} $ver ..."
    mkdir -p "${target%/*}" || return 1
    local tmpzip
    mktemp_pd tmpzip
    download_https "$url" "$tmpzip" "Snell v${major} $ver" \
        || die "Snell v${major}下载失败: $url"
    extract_zip_binary "$tmpzip" snell-server "$target" "Snell v${major}" \
        || die "Snell v${major}安全解压失败"
    rm -f "$tmpzip"
    verify_download "$target" "Snell v${major}" 50000 || return 1
    info "Snell v${major}下载完成"
}

snell_configure() {
    local port="$1" psk="$2" listen_addr="${3:-auto}" mode="${4:-}"
    local ipv6_enabled="false" mode_line=""
    if [ "$listen_addr" = "auto" ]; then
        listen_addr="$PD_LISTEN_HOST"
    fi
    case "$listen_addr" in
        *:*) listen_addr="[$listen_addr]"; ipv6_enabled="true" ;;
    esac
    if has_ipv6; then
        ipv6_enabled="true"
    fi
    if [ -n "$mode" ]; then
        case "$mode" in default|unshaped|unsafe-raw) ;; *) die "Snell v6 mode无效: $mode" ;; esac
        mode_line="mode = ${mode}"
    fi
    atomic_write_file "$(pdir snell)/snell.conf" 600 <<EOF
[snell-server]
listen = ${listen_addr}:${port}
psk = ${psk}
ipv6 = ${ipv6_enabled}
${mode_line}
EOF
}

snell_service_args() {
    echo "-c $(pdir snell)/snell.conf"
}

snell_shadowtls_unit_values() {
    local svc_file="$SYSTEMD_DIR/shadowtls-snell.service"
    [ -f "$svc_file" ] || return 1
    local tls_pass tls_sni tls_proto
    tls_pass=$(unit_password_value "$svc_file" || echo "")
    tls_sni=$(unit_arg_value "--tls" "$svc_file" || echo "")
    [ -n "$tls_pass" ] && [ -n "$tls_sni" ] || return 1
    tls_proto="2"
    grep -q -- '--v3' "$svc_file" 2>/dev/null && tls_proto="3"
    printf '%s\n%s\n%s\n' "$tls_pass" "$tls_sni" "$tls_proto"
}

snell_output() {
    local port="$1" psk="$2" major
    major=$(snell_installed_major 2>/dev/null || echo "${PD_OPT_SNELL_MAJOR:-5}")
    snell_validate_major "$major" || return 1
    local tls_pass="" tls_sni="" tls_proto="" tls_values="" mode="" mode_arg=""
    if [ "$major" = 6 ]; then
        mode=$(snell_current_mode)
        case "$mode" in default|unshaped|unsafe-raw) ;; *) mode=$(state_get snell snell_mode 2>/dev/null || echo default) ;; esac
        case "$mode" in default|unshaped|unsafe-raw) ;; *) mode=default ;; esac
        mode_arg=", mode=${mode}"
    fi
    tls_values=$(snell_shadowtls_unit_values 2>/dev/null || true)
    if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && [ -z "$tls_values" ]; then
        err "ShadowTLS unit存在但凭据无法安全读取，拒绝生成Snell配置"
        return 1
    fi
    if [ -n "$tls_values" ]; then
        tls_pass=$(printf '%s\n' "$tls_values" | sed -n '1p')
        tls_sni=$(printf '%s\n' "$tls_values" | sed -n '2p')
        tls_proto=$(printf '%s\n' "$tls_values" | sed -n '3p')
        [ -n "$tls_proto" ] || tls_proto="2"
    fi
    local host4 host6
    select_output_hosts snell || return 1
    host4="$OUTPUT_HOST4"; host6="$OUTPUT_HOST6"
    if [ -n "$tls_pass" ]; then
        output_header "Snell v${major} + ShadowTLS" "$port"
        echo -e "PSK:     ${GREEN}${psk}${RESET}"
        echo -e "TLS密码: ${GREEN}${tls_pass}${RESET}"
        echo -e "TLS SNI: ${GREEN}${tls_sni}${RESET}"
        echo -e "协议:    ${GREEN}ShadowTLS v${tls_proto}${RESET}"
        echo ""
        echo -e "${CYAN}[Surge 配置]${RESET}"
        echo -e "${GREEN}Proxy = snell, $(format_surge_host "$host4"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, shadow-tls-password=${tls_pass}, shadow-tls-sni=${tls_sni%:*}, shadow-tls-version=${tls_proto}${RESET}"
        [ -n "$host6" ] && echo -e "${GREEN}Proxy-IPv6 = snell, $(format_surge_host "$host6"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, shadow-tls-password=${tls_pass}, shadow-tls-sni=${tls_sni%:*}, shadow-tls-version=${tls_proto}${RESET}"
    else
        output_header "Snell v${major}" "$port"
        echo -e "PSK:    ${GREEN}${psk}${RESET}"
        echo ""
        echo -e "${CYAN}[Surge 配置]${RESET}"
        echo -e "${GREEN}Proxy = snell, $(format_surge_host "$host4"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, tfo=true${RESET}"
        [ -n "$host6" ] && echo -e "${GREEN}Proxy-IPv6 = snell, $(format_surge_host "$host6"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, tfo=true${RESET}"
    fi
    output_footer
}

repair_snell_ipv6() {
    local port psk major mode=""
    port=$(state_get snell "port")
    psk=$(conf_value "psk" "$(pdir snell)/snell.conf" || echo "")
    [ -n "$port" ] && [ -n "$psk" ] || return 0
    major=$(snell_installed_major 2>/dev/null || echo 5)
    if [ "$major" = 6 ]; then
        mode=$(snell_current_mode)
        case "$mode" in default|unshaped|unsafe-raw) ;; *) mode=$(state_get snell snell_mode 2>/dev/null || echo default) ;; esac
        case "$mode" in default|unshaped|unsafe-raw) ;; *) mode=default ;; esac
    fi
    PD_LISTEN_FAMILY="${PD_LISTEN_FAMILY:-$(state_get snell listen_family 2>/dev/null || echo auto)}"
    [ -n "$PD_LISTEN_FAMILY" ] || PD_LISTEN_FAMILY=auto
    local shadowtls_enabled=0
    [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && shadowtls_enabled=1
    prepare_snell_listen_family "$major" "$shadowtls_enabled"

    if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        local svc_file="$SYSTEMD_DIR/shadowtls-snell.service"
        local bin="/opt/shadowtls/shadow-tls" tls_pass tls_sni server_arg v3_arg="--v3"
        tls_pass=$(unit_password_value "$svc_file" || echo "")
        tls_sni=$(unit_arg_value "--tls" "$svc_file" || echo "")
        server_arg=$(unit_arg_value "--server" "$svc_file" || echo "")
        grep -q -- '--v3' "$svc_file" 2>/dev/null || v3_arg=""
        [ -n "$tls_pass" ] && [ -n "$tls_sni" ] && [ -n "$server_arg" ] || return 0
        snell_configure "${server_arg##*:}" "$psk" "127.0.0.1" "$mode" || return 1
        write_shadowtls_unit "$port" "${server_arg##*:}" "$tls_sni" "$tls_pass" "$v3_arg" "$bin" || return 1
        systemctl daemon-reload || return 1
    else
        snell_configure "$port" "$psk" auto "$mode" || return 1
        systemctl daemon-reload || return 1
    fi
}

repair_vless_ipv6() {
    local cfg="$(pdir vless)/config.json"
    [ -f "$cfg" ] || return 0

    PD_LISTEN_FAMILY="${PD_LISTEN_FAMILY:-$(state_get vless listen_family 2>/dev/null || echo auto)}"
    [ -n "$PD_LISTEN_FAMILY" ] || PD_LISTEN_FAMILY=auto
    prepare_listen_family
    if grep -q '"listen"' "$cfg" 2>/dev/null; then
        sed 's/"listen"[[:space:]]*:[[:space:]]*"[^"]*"/"listen": "'"$PD_LISTEN_HOST"'"/' "$cfg" \
            | atomic_write_file "$cfg" 600 || return 1
    else
        awk -v host="$PD_LISTEN_HOST" '{print} /"inbounds"[[:space:]]*:[[:space:]]*\[\{/ && !done {print "    \"listen\": \"" host "\","; done=1}' "$cfg" \
            | atomic_write_file "$cfg" 600 || return 1
    fi
}

repair_anytls_ipv6() {
    local port bin svc args
    port=$(state_get anytls "port")
    [ -n "$port" ] || return 0
    bin=$(pbin anytls)
    svc=$(psvc anytls)
    [ -x "$bin" ] || return 0
    PD_LISTEN_FAMILY="${PD_LISTEN_FAMILY:-$(state_get anytls listen_family 2>/dev/null || echo auto)}"
    [ -n "$PD_LISTEN_FAMILY" ] || PD_LISTEN_FAMILY=auto
    prepare_listen_family
    args=$(anytls_service_args "$port")
    write_systemd "$svc" "$bin" "$args" || return 1
    systemctl daemon-reload || return 1
}

# ============================================================
# ShadowTLS（Snell 增强模式）
# ============================================================

shadowtls_get_version() {
    github_release_version "ihciah/shadow-tls" shadowtls
}

shadowtls_installed_version() {
    local bin="${1:-/opt/shadowtls/shadow-tls}" output
    [ -f "$bin" ] && [ ! -L "$bin" ] && [ -x "$bin" ] || return 1
    output=$("$bin" --version 2>&1) || return 1
    [[ "$output" =~ (^|[[:space:]])v?([0-9]+\.[0-9]+\.[0-9]+)($|[[:space:]]) ]] || return 1
    printf 'v%s\n' "${BASH_REMATCH[2]}"
}

shadowtls_download() {
    local ver="$1" target="$2"
    # shadow-tls release 用 x86_64 / aarch64 而非 amd64 / arm64
    local stls_arch="$ARCH"
    [ "$ARCH" = "amd64" ] && stls_arch="x86_64"
    [ "$ARCH" = "arm64" ] && stls_arch="aarch64"
    local url="https://github.com/ihciah/shadow-tls/releases/download/${ver}/shadow-tls-${stls_arch}-unknown-linux-musl"
    step "下载 ShadowTLS $ver ..."
    download_https "$url" "$target" "ShadowTLS $ver" "ihciah/shadow-tls" "$ver" || return 1
    verify_download "$target" "ShadowTLS" 1000000 || return 1
    chmod 755 "$target" || return 1
    info "ShadowTLS 下载完成"
}

install_shadowtls() (
    local dir=/opt/shadowtls bin ver current_ver work tmp_start=${#_PD_TMPFILES[@]}
    bin="$dir/shadow-tls"
    ver=$(shadowtls_get_version) || return 1
    if [ -x "$bin" ]; then
        current_ver=$(shadowtls_installed_version "$bin" || true)
        if [ "$current_ver" = "$ver" ]; then
            info "ShadowTLS 已是最新版 $ver" >&2
            echo "$bin"
            return 0
        fi
        step "升级 ShadowTLS ${current_ver:-unknown} → $ver ..." >&2
    fi
    trap "cleanup_tmpfiles_from $tmp_start" EXIT
    mktemp_dir_pd work
    shadowtls_download "$ver" "$work/candidate" >&2 || die "ShadowTLS 下载失败"
    mkdir -p "$dir" || return 1
    chmod 755 "$dir" || return 1
    printf '%s\n' "PD-proxy owned resource" | atomic_write_file "$dir/.pd-proxy-owned" 600 \
        || die "写入 ShadowTLS 所有权标记失败"
    mv "$work/candidate" "$bin" || return 1
    echo "$bin"
)

write_shadowtls_unit() {
    local ext_port="$1" int_port="$2" sni="$3" tls_pass="$4" v3_arg="$5" bin="$6" listen
    listen=$(listen_endpoint "$ext_port")
    tls_pass=$(systemd_escape_arg "$tls_pass")
    atomic_write_file "$SYSTEMD_DIR/shadowtls-snell.service" 600 <<EOF
[Unit]
Description=PD-proxy: ShadowTLS for Snell
After=network.target snell.service
Requires=snell.service

[Service]
Type=simple
DynamicUser=yes
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
Environment=MONOIO_FORCE_LEGACY_DRIVER=1
ExecStart=${bin} ${v3_arg} server --listen ${listen} --server 127.0.0.1:${int_port} --tls ${sni} --password ${tls_pass}
Restart=always
RestartSec=5
LimitNOFILE=32768
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes

[Install]
WantedBy=multi-user.target
EOF
}

snell_shadowtls_configure() {
    local ext_port="$1" int_port="$2"
    local sni="$PD_OPT_SNELL_TLS_SNI"
    local tls_pass="$PD_OPT_SNELL_TLS_PASS"
    local tls_version="$PD_OPT_SNELL_TLS_VERSION"
    validate_hostname "$sni" "PD_SNELL_TLS_SNI"
    case "$tls_version" in v3|3) tls_version="v3" ;; v2|2) tls_version="v2" ;; *) die "PD_SNELL_TLS_VERSION仅支持v3或v2，当前: $tls_version" ;; esac
    [ -n "$tls_pass" ] || tls_pass=$(rand_pass)
    PD_OPT_SNELL_TLS_PASS="$tls_pass"
    local v3_arg="--v3"
    [ "$tls_version" = "v2" ] && v3_arg=""
    step "配置ShadowTLS ${tls_version} (SNI: $sni) ..."
    local svc="shadowtls-snell" bin
    if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        bin=$(pbin shadowtls)
        [ -x "$bin" ] && [ -f "$bin" ] && [ ! -L "$bin" ] || die "现有 ShadowTLS 程序无效"
    else
        bin=$(install_shadowtls) || return 1
    fi
    write_shadowtls_unit "$ext_port" "$int_port" "${sni}:443" "$tls_pass" "$v3_arg" "$bin"
    systemctl daemon-reload
    systemctl enable "$svc" >/dev/null || { err "ShadowTLS enable失败"; return 1; }
    systemctl restart "$svc" || { err "ShadowTLS启动失败，查看journalctl -u $svc -n 20"; return 1; }
    info "ShadowTLS ${tls_version}已启动（公网${ext_port} → Snell本机${int_port}）"
}

snell_current_mode() {
    local mode
    mode=$(conf_value mode "$(pdir snell)/snell.conf" 2>/dev/null || true)
    case "$mode" in default|unshaped|unsafe-raw) printf '%s\n' "$mode" ;; *) printf '\n' ;; esac
}

snell_allocate_backend_port() {
    local port attempts=0
    while [ "$attempts" -lt 100 ]; do
        port=$(( (RANDOM % 15000) + 50000 ))
        if ! port_in_use "$port" && ! state_port_range_conflict "$port" "$port" snell; then
            printf '%s\n' "$port"
            return 0
        fi
        attempts=$((attempts + 1))
    done
    err "无法分配Snell内部端口（50000-65000）"
    return 1
}

snell_prepare_manage_network() {
    PD_LISTEN_FAMILY="$(state_get snell listen_family 2>/dev/null || true)"
    [ -n "$PD_LISTEN_FAMILY" ] || PD_LISTEN_FAMILY=auto
    prepare_listen_family
}

snell_enable_shadowtls() {
    state_installed snell || { err "Snell未安装"; return 1; }
    [ ! -f "$SYSTEMD_DIR/shadowtls-snell.service" ] || { warn "ShadowTLS已启用，请使用修改配置"; return 0; }
    snell_prepare_manage_network || return 1
    transaction_begin snell || { transaction_discard_unstarted; return 1; }
    transaction_run snell_enable_shadowtls_impl
}

snell_enable_shadowtls_impl() {
    local port psk major inner current_mode restore_mode="" runtime_mode=""
    port=$(state_get snell port); psk=$(conf_value psk "$(pdir snell)/snell.conf" || true)
    major=$(snell_installed_major)
    [ -n "$port" ] && [ -n "$psk" ] || die "Snell端口或PSK缺失"
    inner=$(snell_allocate_backend_port) || return 1
    current_mode=$(snell_current_mode)
    if [ "$major" = 6 ]; then
        case "$current_mode" in default|unshaped) restore_mode="$current_mode" ;; *) restore_mode=default ;; esac
        runtime_mode=unshaped
    fi
    snell_configure "$inner" "$psk" 127.0.0.1 "$runtime_mode"
    systemctl restart snell || die "Snell切换本机后端监听失败"
    snell_shadowtls_configure "$port" "$inner"
    verify_shadowtls_stack "$port" "$inner" || die "ShadowTLS两层传输验证失败"
    state_set_fields snell \
        "shadowtls_enabled=1" "shadowtls_backend_port=$inner" \
        "shadowtls_sni=$PD_OPT_SNELL_TLS_SNI" "shadowtls_tls_version=${PD_OPT_SNELL_TLS_VERSION#v}" \
        "snell_mode=$runtime_mode" "snell_mode_before_shadowtls=$restore_mode"
    verify_and_record_listen_families snell "$port" tcp shadowtls-snell \
        || die "ShadowTLS公网监听地址族验证失败"
    info "已在不重装Snell的情况下启用ShadowTLS"
    if [ "$major" = 6 ]; then info "请同步更新 Surge 的 ShadowTLS 设置并选择 mode=$runtime_mode"; fi
}

snell_disable_shadowtls() {
    state_installed snell || { err "Snell未安装"; return 1; }
    [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] || { warn "ShadowTLS未启用，当前已是普通Snell"; return 0; }
    snell_prepare_manage_network || return 1
    transaction_begin snell || { transaction_discard_unstarted; return 1; }
    transaction_run snell_disable_shadowtls_impl
}

snell_disable_shadowtls_impl() {
    local port psk major restore_mode="" unit="$SYSTEMD_DIR/shadowtls-snell.service" shadow_dir
    port=$(state_get snell port); psk=$(conf_value psk "$(pdir snell)/snell.conf" || true)
    major=$(snell_installed_major)
    [ -n "$port" ] && [ -n "$psk" ] || die "Snell端口或PSK缺失"
    if [ "$major" = 6 ]; then
        restore_mode=$(state_get snell snell_mode_before_shadowtls 2>/dev/null || true)
        case "$restore_mode" in default|unshaped) ;; *) restore_mode="default" ;; esac
    fi
    unit_is_pd_owned "$unit" || die "ShadowTLS unit所有权无法确认"
    shadow_dir=$(pdir shadowtls) || return 1
    [ -d "$shadow_dir" ] && [ ! -L "$shadow_dir" ] && [ -f "$shadow_dir/.pd-proxy-owned" ] \
        || die "ShadowTLS目录所有权无法确认"
    systemctl disable --now shadowtls-snell >/dev/null || die "停止ShadowTLS失败"
    rm -f "$unit" || die "移除 ShadowTLS unit 失败"
    rm -rf -- "$shadow_dir" || die "移除 ShadowTLS 目录失败"
    if [ "$major" != 6 ]; then
        PD_LISTEN_FAMILY=ipv4
        prepare_listen_family
    fi
    snell_configure "$port" "$psk" auto "$restore_mode"
    systemctl daemon-reload
    systemctl restart snell || die "恢复普通Snell监听失败"
    verify_port "$port" snell tcp || die "普通Snell恢复验证失败"
    state_set_fields snell \
        "shadowtls_enabled=0" "shadowtls_backend_port=" "shadowtls_sni=" "shadowtls_tls_version=" \
        "snell_mode=$restore_mode" "snell_mode_before_shadowtls="
    verify_and_record_listen_families snell "$port" tcp snell \
        || die "普通Snell监听地址族验证失败"
    info "已关闭ShadowTLS并恢复普通Snell；Snell版本和PSK保持不变"
    if [ "$major" = 6 ]; then info "请在 Surge 关闭 ShadowTLS 并选择 mode=$restore_mode"; fi
}

# 只替换唯一且与预期一致的 mode 行，保留监听、密钥和其他配置。
snell_prepare_mode_config() {
    local conf="$1" candidate="$2" current="$3" target="$4"
    case "$target" in default|unshaped) ;; *) return 1 ;; esac
    awk -v current="$current" -v target="$target" '
        /^[[:space:]]*mode[[:space:]]*=/ {
            value=$0
            sub(/^[^=]*=[[:space:]]*/, "", value)
            sub(/[[:space:]]+$/, "", value)
            if (++count != 1 || value != current) exit 1
            sub(/(default|unshaped|unsafe-raw)[[:space:]]*$/, target)
        }
        { print }
        END { if (count != 1) exit 1 }
    ' "$conf" > "$candidate" || { err "无法安全替换 Snell 模式，配置未修改"; return 1; }
}

snell_switch_direct_mode() {
    local expected="$1" target="$2" conf unit="$SYSTEMD_DIR/shadowtls-snell.service" work
    conf="$(pdir snell)/snell.conf"
    case "$expected" in default|unshaped) ;; *) err "原直连模式无效"; return 1 ;; esac
    case "$target" in default|unshaped) ;; *) err "目标直连模式无效"; return 1 ;; esac
    # 菜单确认后才取得写锁，必须重新检查当前配置和 ShadowTLS 状态。
    state_installed snell && [ "$(snell_installed_major)" = 6 ] &&
        unit_is_pd_owned "$SYSTEMD_DIR/snell.service" &&
        [ "$(state_get snell shadowtls_enabled)" = 0 ] && [ ! -e "$unit" ] && [ ! -L "$unit" ] &&
        [ -f "$conf" ] && [ ! -L "$conf" ] && [ "$(snell_current_mode)" = "$expected" ] ||
        { err "Snell v6 直连配置已变化或无法确认，请重新检查"; return 1; }
    if [ "$expected" = "$target" ]; then info "当前已是 ${target}，无需重启"; return 0; fi
    assert_owned_resources_safe snell || return 1
    systemctl is-active --quiet snell && verify_running_protocol snell verify_only ||
        { err "请先检查 Snell 的运行状态和监听"; return 1; }

    # 直连切换只写 snell.conf，最后一步原子提交状态。回滚无需操作其他服务或防火墙。
    make_recovery_dir work || return 1
    cp -p "$conf" "$work/original" || { err "备份 Snell 配置失败"; return 1; }
    snell_prepare_mode_config "$work/original" "$work/candidate" "$expected" "$target" || return 1
    atomic_write_file "$conf" 600 < "$work/candidate" || { err "写入 Snell 配置失败"; return 1; }
    if (
        systemctl restart snell || exit 1
        verify_running_protocol snell verify_only || exit 1
        state_set_fields snell "snell_mode=$target" || exit 1
    ); then
        info "Snell 直连模式已切换到 ${target}。请在 Surge 选择 ${target}，保持 ShadowTLS 关闭，再验证真实代理请求。"
        return 0
    fi
    err "Snell 切换失败，正在恢复原配置"
    if atomic_write_file "$conf" 600 < "$work/original" &&
        systemctl restart snell && verify_running_protocol snell verify_only; then
        info "已恢复 $expected 模式，客户端无需修改"
    else
        err "Snell 回滚未能确认成功，请检查配置、服务和监听"
        retain_recovery "$work"
    fi
    return 1
}

# 仅在用户确认后迁移旧配置。写锁内复核两层服务，避免菜单打开期间节点已变化。
snell_migrate_shadowtls_mode() {
    local conf unit="$SYSTEMD_DIR/shadowtls-snell.service" inner candidate
    conf="$(pdir snell)/snell.conf"
    state_installed snell && [ "$(snell_installed_major)" = 6 ] &&
        [ "$(state_get snell shadowtls_enabled)" = 1 ] &&
        unit_is_pd_owned "$SYSTEMD_DIR/snell.service" && unit_is_pd_owned "$unit" &&
        [ -f "$conf" ] && [ ! -L "$conf" ] && [ "$(snell_current_mode)" = unsafe-raw ] ||
        { err "仅可迁移 PD 管理的 Snell v6 + ShadowTLS 旧版 unsafe-raw 节点"; return 1; }
    inner=$(state_get snell shadowtls_backend_port) || return 1
    [[ "$inner" =~ ^[0-9]+$ ]] && [ "$(conf_value listen "$conf")" = "127.0.0.1:$inner" ] &&
        [ "$(unit_arg_value --server "$unit")" = "127.0.0.1:$inner" ] ||
        { err "ShadowTLS 后端与 Snell 监听不一致，已取消迁移"; return 1; }
    systemctl is-active --quiet snell && systemctl is-active --quiet shadowtls-snell &&
        verify_running_protocol snell verify_only ||
        { err "请先检查 Snell 和 ShadowTLS 的运行状态及监听"; return 1; }

    mktemp_pd candidate
    snell_prepare_mode_config "$conf" "$candidate" unsafe-raw unshaped || return 1
    transaction_begin snell || { transaction_discard_unstarted; return 1; }
    transaction_run snell_migrate_shadowtls_mode_impl "$conf" "$candidate"
}

snell_migrate_shadowtls_mode_impl() {
    atomic_write_file "$1" 600 < "$2" || die "写入 Snell 配置失败"
    systemctl restart snell shadowtls-snell || die "重启 Snell 与 ShadowTLS 失败"
    verify_running_protocol snell || die "Snell、ShadowTLS 或监听地址族验证失败"
    state_set_fields snell snell_mode=unshaped || die "保存 Snell 模式失败"
    info "服务端已切换到 unshaped。请将所有客户端的 Snell v6 模式改为 unshaped，保留 ShadowTLS，再验证真实代理请求。"
}

snell_reconfigure_shadowtls() {
    state_installed snell || { err "Snell未安装"; return 1; }
    [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] || { err "ShadowTLS未启用，请先启用"; return 1; }
    snell_prepare_manage_network || return 1
    transaction_begin snell || { transaction_discard_unstarted; return 1; }
    transaction_run snell_reconfigure_shadowtls_impl
}

snell_reconfigure_shadowtls_impl() {
    local port inner
    port=$(state_get snell port)
    inner=$(state_get snell shadowtls_backend_port 2>/dev/null || true)
    if ! [[ "$inner" =~ ^[0-9]+$ ]]; then
        inner=$(unit_arg_value --server "$SYSTEMD_DIR/shadowtls-snell.service" 2>/dev/null || true)
        inner="${inner##*:}"
    fi
    [[ "$port" =~ ^[0-9]+$ ]] && [[ "$inner" =~ ^[0-9]+$ ]] \
        || die "ShadowTLS端口状态缺失"
    snell_shadowtls_configure "$port" "$inner"
    verify_shadowtls_stack "$port" "$inner" || die "修改后的ShadowTLS验证失败"
    state_set_fields snell \
        "shadowtls_enabled=1" "shadowtls_backend_port=$inner" \
        "shadowtls_sni=$PD_OPT_SNELL_TLS_SNI" "shadowtls_tls_version=${PD_OPT_SNELL_TLS_VERSION#v}"
    info "ShadowTLS配置已更新，Snell未重装"
}

# ---- Hysteria2 ----
HY2_RELEASE_REPO="HyNetworks/hysteria"

hy2_get_version() {
    github_release_version "${HY2_RELEASE_REPO}" hy2
}

hy2_download() {
    local ver="$1" target="${2:-$(pbin hy2)}"
    local url="https://github.com/${HY2_RELEASE_REPO}/releases/download/app/${ver}/hysteria-linux-${ARCH}"
    step "下载 Hysteria2 $ver ..."
    mkdir -p "${target%/*}" || return 1
    local tmpbin
    mktemp_pd tmpbin
    download_https "$url" "$tmpbin" "Hysteria2 $ver" "$HY2_RELEASE_REPO" "app/$ver" \
        || { rm -f "$tmpbin"; die "Hysteria2 下载失败: $url"; }
    verify_download "$tmpbin" "Hysteria2" 5000000 || return 1
    chmod 755 "$tmpbin" || return 1
    mv "$tmpbin" "$target" || return 1
    info "Hysteria2 下载完成"
}

hy2_configure() {
    local port="$1" pass="$2"
    local listen
    listen=$(listen_endpoint "$port")
    validate_hy2_hop
    if [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null; then
        if ! check_nftables; then
            local virt=$(detect_virt)
            if [ "$virt" != "none" ]; then
                warn "当前环境为 $virt 容器，不支持 nftables 端口跳跃"
            else
                warn "系统不支持 nftables，端口跳跃将不可用。需要内核 4.18+ 和 nf_tables 模块"
            fi
            warn "已降级为单端口模式，如需跳跃端口请使用支持 nftables 的 VPS"
            PD_OPT_HY2_HOP=0
        fi
    fi
    if [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null; then
        local last_port=$((port + PD_OPT_HY2_HOP - 1))
        local i
        for i in $(seq 1 $((PD_OPT_HY2_HOP - 1))); do
            local hp=$((port + i))
            if ss -tlnp 2>/dev/null | grep -q ":${hp} " || ss -ulnp 2>/dev/null | grep -q ":${hp} "; then
                warn "跳跃端口 $hp 已被占用，端口跳跃可能不可用"
            fi
        done
        # Hysteria2 只监听主端口，额外端口通过 nft redirect 转发到主端口。
        listen=$(listen_endpoint "$port")
        info "端口跳跃: ${port}-${last_port} (${PD_OPT_HY2_HOP} 个端口)"
    fi
    atomic_write_file "$(pdir hy2)/config.yaml" 600 <<EOF
listen: "${listen}"

tls:
  cert: $(pdir hy2)/cert.crt
  key: $(pdir hy2)/cert.key

auth:
  type: password
  password: ${pass}

masquerade:
  type: proxy
  proxy:
    url: https://www.bing.com/
    rewriteHost: true
EOF
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout "$(pdir hy2)/cert.key" -out "$(pdir hy2)/cert.crt" \
        -days 3650 -nodes -subj "/CN=bing.com" >/dev/null 2>&1 \
        || die "Hysteria2 证书生成失败"
    chmod 600 "$(pdir hy2)/config.yaml" "$(pdir hy2)/cert.key" "$(pdir hy2)/cert.crt"
    [ "$(id -u)" != 0 ] || chown root:root "$(pdir hy2)/config.yaml" "$(pdir hy2)/cert.key" "$(pdir hy2)/cert.crt"
}

hy2_service_args() {
    echo "server -c $(pdir hy2)/config.yaml"
}

hy2_output() {
    local port="$1" pass="$2"
    local host4 host6
    select_output_hosts hy2 || return 1
    host4="$OUTPUT_HOST4"; host6="$OUTPUT_HOST6"
    output_header "Hysteria2" "$port"
    echo -e "密码:   ${GREEN}${pass}${RESET}"
    echo ""
    echo -e "${CYAN}[Surge 配置]${RESET}"
    local hop_count
    hop_count=$(state_get hy2 hop)
    if [ "${hop_count:-0}" -ge 3 ] 2>/dev/null; then
        local last_port=$((port + hop_count - 1))
        echo -e "${GREEN}Proxy = hysteria2, $(format_surge_host "$host4"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true, port-hopping=${port}-${last_port}${RESET}"
        [ -n "$host6" ] && echo -e "${GREEN}Proxy-IPv6 = hysteria2, $(format_surge_host "$host6"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true, port-hopping=${port}-${last_port}${RESET}"
    else
        echo -e "${GREEN}Proxy = hysteria2, $(format_surge_host "$host4"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true${RESET}"
        [ -n "$host6" ] && echo -e "${GREEN}Proxy-IPv6 = hysteria2, $(format_surge_host "$host6"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true${RESET}"
    fi
    echo ""
    echo -e "${CYAN}[Shadowrocket]${RESET}"
    if [ "${hop_count:-0}" -ge 3 ] 2>/dev/null; then
        local uri_last_port=$((port + hop_count - 1))
        gen_qr "hysteria2://${pass}@${host4}:${port}-${uri_last_port}?sni=www.bing.com&insecure=1#PD-HY2"
        [ -n "$host6" ] && echo -e "${GREEN}hysteria2://${pass}@${host6}:${port}-${uri_last_port}?sni=www.bing.com&insecure=1#PD-HY2-IPv6${RESET}"
    else
        gen_qr "hysteria2://${pass}@${host4}:${port}?sni=www.bing.com&insecure=1#PD-HY2"
        [ -n "$host6" ] && echo -e "${GREEN}hysteria2://${pass}@${host6}:${port}?sni=www.bing.com&insecure=1#PD-HY2-IPv6${RESET}"
    fi
    output_footer
}

# ---- VLESS Reality ----
vless_get_version() {
    github_release_version "XTLS/Xray-core" vless
}

vless_download() {
    local ver="$1" target="${2:-$(pbin vless)}"
    local arch_suffix="64"
    [ "$ARCH" = "arm64" ] && arch_suffix="arm64-v8a"
    require_version "$ver" "Xray"
    local url="https://github.com/XTLS/Xray-core/releases/download/${ver}/Xray-linux-${arch_suffix}.zip"
    step "下载 Xray-core $ver ..."
    mkdir -p "${target%/*}" || return 1
    local tmpzip
    mktemp_pd tmpzip
    download_https "$url" "$tmpzip" "Xray $ver" "XTLS/Xray-core" "$ver" \
        || die "Xray 下载失败: $url"
    extract_zip_binary "$tmpzip" xray "$target" "Xray" \
        || die "Xray 安全解压失败"
    rm -f "$tmpzip"
    verify_download "$target" "Xray" 5000000 || return 1
    info "Xray-core 下载完成"
}

vless_valid_dest() {
    local host="${1%:*}" port="${1##*:}"
    [[ "$1" == *:* && "$port" =~ ^[1-9][0-9]{0,4}$ && "$port" -le 65535 ]] &&
        { forward_is_domain "$host" || valid_ipv4 "$host"; }
}

vless_valid_names() {
    local list="$1" name
    [[ -n "$list" && "$list" != *, && "$list" != *$'\n'* ]] || return 1
    while :; do
        name="${list%%,*}"
        forward_is_domain "$name" || return 1
        [[ "$list" == *,* ]] || break
        list="${list#*,}"
    done
}

vless_valid_fp() {
    case "$1" in chrome|firefox|safari|ios|randomized) return 0 ;; *) return 1 ;; esac
}

# 目标地址决定连接位置，SNI 决定证书校验名。只检查握手，不发送 HTTP 请求。
vless_probe_target() {
    local dest="$1" sni="$2" result rc=0
    vless_valid_dest "$dest" && forward_is_domain "$sni" || { err "目标或 SNI 格式无效"; return 1; }
    result=$(LC_ALL=C timeout -k 2 8 openssl s_client -connect "$dest" -servername "$sni" \
        -verify_hostname "$sni" -verify_return_error -tls1_3 -alpn h2 -no_ign_eof </dev/null 2>&1) || rc=$?
    # 不回显 OpenSSL 输出（可能含会话密钥）。
    case "$rc:$result" in
        0:*) ;;
        124:*|137:*) err "目标连接或握手超时"; return 1 ;;
        127:*) err "缺少 timeout 或 openssl"; return 1 ;;
        *getaddrinfo*|*BIO_lookup*|*"Name or service not known"*) err "目标域名解析失败"; return 1 ;;
        *"certificate verify failed"*|*"verify error:"*) err "证书验证失败，请检查 SNI、系统时间和 CA"; return 1 ;;
        *"connect:errno"*|*"Connection refused"*) err "目标 TCP 端口不可达"; return 1 ;;
        *) err "目标 TLS 1.3 握手失败"; return 1 ;;
    esac
    grep -Fxq 'ALPN protocol: h2' <<< "$result" || { err "目标未协商 HTTP/2"; return 1; }
    grep -Fq 'Verify return code: 0 (ok)' <<< "$result" || { err "无法确认目标证书"; return 1; }
}

vless_test_config() {
    local bin="$1" cfg="$2"
    [ -f "$bin" ] && [ -x "$bin" ] && [ ! -L "$bin" ] && [ -f "$cfg" ] && [ ! -L "$cfg" ] &&
        timeout -k 2 12 "$bin" run -test -c "$cfg" >/dev/null 2>&1 ||
        { err "Xray 配置校验失败或超时，请检查程序与配置"; return 1; }
}

# 旧版没有 .sni，客户端一直使用目标主机名。显式指定多项时首项用于客户端。
vless_read_profile() {
    local base="$1" item
    [ -d "$base" ] && [ ! -L "$base" ] || return 1
    for item in .dest .fp .transport .pubkey .shortid config.json; do
        [ -s "$base/$item" ] && [ -f "$base/$item" ] && [ ! -L "$base/$item" ] || return 1
    done
    [ ! -L "$base/.sni" ] && [ "$(cat "$base/.transport")" = tcp ] || return 1
    VL_DEST=$(cat "$base/.dest") || return 1
    VL_FP=$(cat "$base/.fp") || return 1
    VL_NAMES="${VL_DEST%:*}"
    if [ -e "$base/.sni" ]; then
        [ -f "$base/.sni" ] && VL_NAMES=$(cat "$base/.sni") || return 1
    fi
    vless_valid_dest "$VL_DEST" && vless_valid_names "$VL_NAMES" && vless_valid_fp "$VL_FP"
}

# 只修改 PD 管理的单入站。通过文件读取认证信息，避免放进命令行或诊断消息。
vless_check_profile() {
    local base="$1" port="$2"
    jq -e -s --arg dest "$VL_DEST" --arg names "$VL_NAMES" --arg port "$port" \
        --rawfile sid "$base/.shortid" --rawfile pub "$base/.pubkey" '
        length == 1 and (.[0].inbounds | length == 1) and (.[0].inbounds[0] |
        .protocol == "vless" and (.port | tostring) == $port and
        (.settings.clients | length == 1) and (.settings.clients[0].id | length > 0) and
        .settings.clients[0].flow == "xtls-rprx-vision" and
        .streamSettings.network == "tcp" and .streamSettings.security == "reality" and
        (.streamSettings.realitySettings |
        .dest == $dest and (has("target") | not) and (.privateKey | length > 0) and
        (.serverNames | type == "array") and (($names | split(",")) - .serverNames | length == 0) and
        ($pub | rtrimstr("\n") | test("^[A-Za-z0-9_-]{43}$")) and
        ($sid | rtrimstr("\n") | test("^[0-9a-fA-F]{16}$")) and
        .shortIds == [($sid | rtrimstr("\n"))]))' "$base/config.json" >/dev/null 2>&1
}

vless_prepare_install() {
    case "$PD_OPT_VLESS_TRANSPORT" in
        tcp) ;;
        grpc|ws) warn "VLESS Reality 仅启用 TCP Vision；忽略其他传输设置" ;;
        *) err "PD_VLESS_TRANSPORT 仅支持 tcp"; return 1 ;;
    esac
    vless_valid_dest "$PD_OPT_VLESS_DEST" || { err "PD_VLESS_DEST 应为域名:端口或 IPv4:端口"; return 1; }
    vless_valid_names "$PD_OPT_VLESS_SNI" || { err "PD_VLESS_SNI 应为域名，多项用逗号分隔"; return 1; }
    vless_valid_fp "$PD_OPT_VLESS_FP" || { err "PD_VLESS_FP 无效"; return 1; }
    step "检查 REALITY 目标的 TLS 1.3、证书和 HTTP/2 ..."
    vless_probe_target "$PD_OPT_VLESS_DEST" "${PD_OPT_VLESS_SNI%%,*}"
}

vless_configure() {
    local port="$1" uuid="$2" base dest="$PD_OPT_VLESS_DEST" snames_json
    base=$(pdir vless) || return 1
    snames_json=$(jq -cn --arg names "$PD_OPT_VLESS_SNI" '$names | split(",") | unique') || return 1

    step "生成 Reality 密钥..."
    local keys
    keys=$("$(pbin vless)" x25519 2>/dev/null) || die "Xray x25519 密钥生成失败"
    local privkey
    privkey=$(awk '/Private/{print $NF; exit}' <<< "$keys")
    local pubkey
    pubkey=$(awk '/Public|^Password:/{print $NF; exit}' <<< "$keys")
    local shortid
    shortid=$(openssl rand -hex 8 2>/dev/null || head -c 8 /dev/urandom | od -An -tx1 | tr -d ' \n') || return 1
    [[ "$privkey" =~ ^[A-Za-z0-9_-]{43}$ && "$pubkey" =~ ^[A-Za-z0-9_-]{43}$ && "$shortid" =~ ^[0-9a-fA-F]{16}$ ]] ||
        die "Reality 密钥生成结果异常"
    local listen_host="$PD_LISTEN_HOST"
    atomic_write_file "$base/.pubkey" 600 <<< "$pubkey" || return 1
    atomic_write_file "$base/.shortid" 600 <<< "$shortid" || return 1
    atomic_write_file "$base/.dest" 600 <<< "$dest" || return 1
    atomic_write_file "$base/.sni" 600 <<< "$PD_OPT_VLESS_SNI" || return 1
    atomic_write_file "$base/.transport" 600 <<< tcp || return 1
    atomic_write_file "$base/.fp" 600 <<< "$PD_OPT_VLESS_FP" || return 1
    atomic_write_file "$base/config.json" 600 <<EOF || return 1
{
  "inbounds": [{
    "listen": "$(json_escape "$listen_host")",
    "port": ${port},
    "protocol": "vless",
    "settings": {
      "clients": [{"id": "${uuid}", "flow": "xtls-rprx-vision"}],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "dest": "$(json_escape "$dest")",
        "serverNames": ${snames_json},
        "privateKey": "$(json_escape "$privkey")",
        "shortIds": ["$(json_escape "$shortid")"]
      }
    },
    "sniffing": {"enabled": true, "destOverride": ["http", "tls"]}
  }],
  "outbounds": [{"protocol": "freedom"}]
}
EOF
    vless_test_config "$(pbin vless)" "$base/config.json"
}

vless_service_args() {
    echo "run -c $(pdir vless)/config.json"
}

vless_apply_profile() {
    local base="$1" candidate="$2" dest="$3" names="$4" fp="$5"
    atomic_write_file "$base/config.json" 600 < "$candidate" || return 1
    atomic_write_file "$base/.dest" 600 <<< "$dest" || return 1
    atomic_write_file "$base/.sni" 600 <<< "$names" || return 1
    atomic_write_file "$base/.fp" 600 <<< "$fp" || return 1
    if [ "$6" = active ]; then
        systemctl restart xray || { err "Xray 重启失败"; return 1; }
        verify_running_protocol vless || { err "Xray 监听复核失败"; return 1; }
    fi
}

vless_reconfigure() {
    local dest="$1" names="$2" fp="$3" base port work bin active
    local VL_DEST VL_NAMES VL_FP
    state_installed vless || { err "VLESS 未安装"; return 1; }
    base=$(pdir vless) || return 1
    bin=$(pbin vless) || return 1
    port=$(state_get vless port) || return 1
    unit_is_pd_owned "$SYSTEMD_DIR/xray.service" &&
        vless_read_profile "$base" || { err "VLESS 资源或配置异常，拒绝修改"; return 1; }
    [ "$VL_DEST" = "$4" ] && [ "$VL_NAMES" = "$5" ] && [ "$VL_FP" = "$6" ] ||
        { err "VLESS 设置已变化，请重新确认"; return 1; }
    vless_valid_dest "$dest" && vless_valid_names "$names" && vless_valid_fp "$fp" ||
        { err "目标、SNI 或指纹无效"; return 1; }
    if [ "$VL_DEST" = "$dest" ] && [ "$VL_NAMES" = "$names" ] && [ "$VL_FP" = "$fp" ]; then
        info "设置未变化"; return 0
    fi
    command -v jq >/dev/null 2>&1 || { err "旧节点修改配置需要 jq，请先安装 jq"; return 1; }
    vless_check_profile "$base" "$port" || { err "当前配置与 VLESS 记录不一致，拒绝覆盖"; return 1; }
    if [ "$VL_DEST" = "$dest" ] && [ "$VL_NAMES" = "$names" ]; then
        atomic_write_file "$base/.fp" 600 <<< "$fp" || return 1
    else
        vless_probe_target "$dest" "${names%%,*}" || return 1
        mktemp_dir_pd work
        jq --arg dest "$dest" --arg names "$names" '
            .inbounds[0].streamSettings.realitySettings |=
            (.dest = $dest | .serverNames = ($names | split(",") | unique))
        ' "$base/config.json" > "$work/config.json" 2>/dev/null || return 1
        vless_test_config "$bin" "$work/config.json" || return 1
        active=$(systemctl show --property=ActiveState --value xray) || { err "无法确认 Xray 状态"; return 1; }
        case "$active" in active|inactive) ;; *) err "请等待 Xray 状态稳定或先排查服务异常"; return 1 ;; esac
        transaction_begin vless || { transaction_discard_unstarted; return 1; }
        if ! grep -Fq "xray $([ "$active" = active ] && echo 1 || echo 0) " "$_PD_TXN_DIR/services"; then
            transaction_discard_unstarted
            err "Xray 运行状态已变化，请重新确认"
            return 1
        fi
        transaction_run vless_apply_profile "$base" "$work/config.json" "$dest" "$names" "$fp" "$active" || return 1
    fi
    info "设置已保存，请用 sudo pd --config vless 重新导入客户端并验证"
}

vless_output() {
    local port="$1" uuid="$2" style="${3:-full}" base pubkey shortid
    local VL_DEST VL_NAMES VL_FP sni link link6="" query
    base=$(pdir vless) || return 1
    vless_read_profile "$base" || { err "VLESS 目标、SNI 或配置文件异常，拒绝输出"; return 1; }
    if command -v jq >/dev/null 2>&1 && ! vless_check_profile "$base" "$port"; then
        err "VLESS 配置与客户端记录不一致，拒绝输出"
        return 1
    fi
    pubkey=$(cat "$base/.pubkey") || return 1
    shortid=$(cat "$base/.shortid") || return 1
    [ -n "$uuid" ] && [ -n "$pubkey" ] && [ -n "$shortid" ] || { err "VLESS 凭据不完整，拒绝生成配置"; return 1; }
    select_output_hosts vless || return 1
    sni="${VL_NAMES%%,*}"
    query="encryption=none&security=reality&sni=${sni}&fp=${VL_FP}&pbk=${pubkey}&sid=${shortid}&type=tcp&flow=xtls-rprx-vision"
    link="vless://${uuid}@${OUTPUT_HOST4}:${port}?${query}#PD-VLESS"
    [ -z "$OUTPUT_HOST6" ] || link6="vless://${uuid}@${OUTPUT_HOST6}:${port}?${query}#PD-VLESS-IPv6"
    if [ "$style" = plain ]; then
        printf '%s\n' "$link"
        [ -z "$link6" ] || printf '%s\n' "$link6"
        return 0
    fi
    output_header "VLESS Reality" "$port"
    printf '目标: %s\nSNI:  %s\n传输: TCP Vision\n指纹: %s\n\n' "$VL_DEST" "$sni" "$VL_FP"
    echo -e "${CYAN}[客户端导入]${RESET}"
    gen_qr "$link"
    echo ""
    echo -e "${CYAN}[通用链接]${RESET}"
    echo -e "${GREEN}${link}${RESET}"
    [ -n "$link6" ] && echo -e "${GREEN}${link6}${RESET}"
    output_footer
}

# ---- AnyTLS ----
anytls_backend() {
    local backend=""
    backend=$(state_get anytls backend 2>/dev/null || true)
    [ -n "$backend" ] || backend=$(cat "$(pdir anytls)/.backend" 2>/dev/null || true)
    if [ -z "$backend" ]; then
        if [ -x "$(pdir anytls)/anytls-server" ] && [ ! -x "$(pdir anytls)/sing-box" ]; then
            backend="anytls-go"
        else
            backend="${PD_OPT_ANYTLS_BACKEND:-sing-box}"
        fi
    fi
    case "$backend" in
        sing-box|anytls-go) printf '%s
' "$backend" ;;
        *) die "PD_ANYTLS_BACKEND 仅支持 sing-box 或 anytls-go，当前: $backend" ;;
    esac
}

anytls_bin_path() {
    case "$(anytls_backend)" in
        sing-box) echo "$(pdir anytls)/sing-box" ;;
        anytls-go) echo "$(pdir anytls)/anytls-server" ;;
    esac
}

anytls_get_version() {
    local backend v
    backend=$(anytls_backend) || return 1
    case "$backend" in
        sing-box)
            if [ -n "${PD_OPT_ANYTLS_SINGBOX_VERSION:-}" ]; then
                v="v${PD_OPT_ANYTLS_SINGBOX_VERSION#v}"
                valid_update_version "$v" || { err "$(release_failure_hint 64 anytls)"; return 64; }
                echo "$v"
                return 0
            fi
            github_release_version SagerNet/sing-box anytls ;;
        anytls-go) github_release_version anytls/anytls-go anytls ;;
        *) return 1 ;;
    esac
}

anytls_download_singbox() {
    local ver="$1" target="$2" arch_asset="$ARCH"
    local ver_num="${ver#v}"
    require_version "$ver" "sing-box"
    case "$arch_asset" in amd64|arm64) ;; *) die "sing-box AnyTLS 仅支持当前脚本已验证架构 amd64/arm64，当前: $arch_asset" ;; esac
    local asset="sing-box-${ver_num}-linux-${arch_asset}.tar.gz"
    local url="https://github.com/SagerNet/sing-box/releases/download/${ver}/${asset}"
    step "下载 sing-box $ver ..."
    local tmptgz
    mktemp_pd tmptgz
    download_https "$url" "$tmptgz" "sing-box $ver" "SagerNet/sing-box" "$ver" "$asset" \
        || die "sing-box 下载失败: $url"
    extract_targz_binary "$tmptgz" sing-box "$target" "sing-box" \
        || die "sing-box 安全解压失败"
    rm -f "$tmptgz"
    verify_download "$target" "sing-box" 5000000 || return 1
    info "sing-box 下载完成"
}

anytls_download_legacy() {
    local ver="$1" target="$2"
    local ver_num="${ver#v}"
    local url="https://github.com/anytls/anytls-go/releases/download/${ver}/anytls_${ver_num}_linux_${ARCH}.zip"
    step "下载 AnyTLS $ver ..."
    local tmpzip
    mktemp_pd tmpzip
    download_https "$url" "$tmpzip" "AnyTLS $ver" "anytls/anytls-go" "$ver" \
        || die "AnyTLS 下载失败: $url"
    extract_zip_binary "$tmpzip" anytls-server "$target" "AnyTLS" \
        || die "AnyTLS 安全解压失败"
    rm -f "$tmpzip"
    verify_download "$target" "AnyTLS" 1000000 || return 1
    info "AnyTLS 下载完成"
}

anytls_download() {
    local ver="$1" target="${2:-}" backend="${3:-}"
    [ -n "$backend" ] || backend=$(anytls_backend) || return 1
    if [ -z "$target" ]; then
        target=$(pbin anytls) || return 1
        mkdir -p "${target%/*}" || return 1
        chmod 755 "${target%/*}" || return 1
    fi
    case "$backend" in
        sing-box) anytls_download_singbox "$ver" "$target" ;;
        anytls-go) anytls_download_legacy "$ver" "$target" ;;
        *) err "无法确认 AnyTLS 后端"; return 1 ;;
    esac
}

anytls_cert_paths() {
    local domain="$1"
    local cert="${PD_OPT_ANYTLS_CERT_PATH:-}"
    local key="${PD_OPT_ANYTLS_KEY_PATH:-}"
    if [ -z "$cert" ] || [ -z "$key" ]; then
        cert="/etc/letsencrypt/live/${domain}/fullchain.pem"
        key="/etc/letsencrypt/live/${domain}/privkey.pem"
    fi
    printf '%s
%s
' "$cert" "$key"
}

anytls_prepare_cert() {
    local domain="$1" mode="$PD_OPT_ANYTLS_CERT_MODE" cert key paths
    paths=$(anytls_cert_paths "$domain")
    cert=$(printf '%s
' "$paths" | sed -n '1p')
    key=$(printf '%s
' "$paths" | sed -n '2p')
    case "$mode" in
        auto)
            if [ -s "$cert" ] && [ -s "$key" ]; then
                mode="existing"
            else
                mode="acme"
            fi ;;
        existing|acme|self-signed) ;;
        *) die "PD_ANYTLS_CERT_MODE 仅支持 auto/existing/acme/self-signed，当前: $mode" ;;
    esac
    case "$mode" in
        existing)
            [ -s "$cert" ] && [ -s "$key" ] || die "证书不存在，请设置 PD_ANYTLS_CERT_MODE=acme 或提供 PD_ANYTLS_CERT_PATH/PD_ANYTLS_KEY_PATH" ;;
        acme)
            command -v certbot >/dev/null 2>&1 || {
                info "安装 certbot ..."
                apt-get update -qq || die "apt-get update 失败，请检查网络"
                apt-get install -y -qq certbot >/dev/null || die "certbot 安装失败"
            }
            if [ ! -s "$cert" ] || [ ! -s "$key" ]; then
                warn "将使用 certbot standalone 为 $domain 申请证书；请确保 DNS 已解析到本机，80/TCP 未被占用且云防火墙已放行。"
                if port_in_use 80; then
                    die "80/TCP 已被占用，certbot standalone 无法申请证书；请先释放 80 端口，或设置 PD_ANYTLS_CERT_MODE=existing 并提供证书路径"
                fi
                certbot certonly --standalone -d "$domain" --agree-tos --register-unsafely-without-email --non-interactive \
                    || die "Let's Encrypt 证书申请失败"
            fi ;;
        self-signed)
            cert="$(pdir anytls)/certs/fullchain.pem"
            key="$(pdir anytls)/certs/privkey.pem"
            mkdir -p "$(pdir anytls)/certs"
            if [ ! -s "$cert" ] || [ ! -s "$key" ]; then
                warn "正在生成自签证书，仅建议测试/备用；Surge 输出会带 skip-cert-verify=true"
                openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
                    -subj "/CN=${domain}" -keyout "$key" -out "$cert" >/dev/null 2>&1 \
                    || die "自签证书生成失败"
            fi ;;
    esac
    [ -s "$cert" ] && [ -s "$key" ] || die "证书文件无效: $cert / $key"
    printf '%s
' "$cert" | atomic_write_file "$(pdir anytls)/.cert" 600
    printf '%s
' "$key" | atomic_write_file "$(pdir anytls)/.key" 600
    printf '%s
' "$mode" | atomic_write_file "$(pdir anytls)/.cert_mode" 600
}

anytls_configure_singbox() {
    local port="$1" pass="$2"
    local domain="${PD_OPT_ANYTLS_DOMAIN:-}"
    local sni="${PD_OPT_ANYTLS_SNI:-}"
    local reuse="${PD_OPT_ANYTLS_REUSE:-auto}"
    [ -n "$domain" ] || domain="${sni:-${PUBLIC_HOST:-}}"
    [ -n "$domain" ] || die "sing-box AnyTLS 稳定模式需要域名：请设置 PD_ANYTLS_DOMAIN=node.example.com 或 PD_PUBLIC_HOST=node.example.com"
    validate_hostname "$domain" "PD_ANYTLS_DOMAIN"
    [ -n "$sni" ] || sni="$domain"
    validate_hostname "$sni" "PD_ANYTLS_SNI"
    [ "$sni" = "$domain" ] || die "AnyTLS sing-box 稳定模式要求 PD_ANYTLS_SNI 与 PD_ANYTLS_DOMAIN 相同，以保证 TLS 证书主机名校验；当前 SNI=$sni domain=$domain"
    case "$reuse" in auto|true|false) ;; *) die "PD_ANYTLS_REUSE 仅支持 auto/true/false，当前: $reuse" ;; esac
    anytls_prepare_cert "$domain"
    local cert key cert_mode listen_json padding_json=""
    cert=$(cat "$(pdir anytls)/.cert")
    key=$(cat "$(pdir anytls)/.key")
    cert_mode=$(cat "$(pdir anytls)/.cert_mode")
    listen_json=$(json_escape "$PD_LISTEN_HOST")
    case "$PD_OPT_ANYTLS_PADDING" in
        standard|default|auto) padding_json='' ;;
        none) padding_json=',
      "padding_scheme": []' ;;
        *) die "sing-box AnyTLS 目前支持 PD_ANYTLS_PADDING=standard/default/auto/none，当前: $PD_OPT_ANYTLS_PADDING" ;;
    esac
    printf '%s
' "sing-box" | atomic_write_file "$(pdir anytls)/.backend" 600
    printf '%s
' "$pass" | atomic_write_file "$(pdir anytls)/.password" 600
    printf '%s
' "$sni" | atomic_write_file "$(pdir anytls)/.sni" 600
    printf '%s
' "$domain" | atomic_write_file "$(pdir anytls)/.domain" 600
    printf '%s
' "${PD_OPT_ANYTLS_PADDING:-standard}" | atomic_write_file "$(pdir anytls)/.padding" 600
    printf '%s
' "$reuse" | atomic_write_file "$(pdir anytls)/.reuse" 600
    printf '%s
' "$cert_mode" | atomic_write_file "$(pdir anytls)/.cert_mode" 600
    atomic_write_file "$(pdir anytls)/config.json" 600 <<EOF
{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "inbounds": [
    {
      "type": "anytls",
      "tag": "anytls-in",
      "listen": "${listen_json}",
      "listen_port": ${port},
      "users": [
        {
          "name": "pd",
          "password": "$(json_escape "$pass")"
        }
      ]${padding_json},
      "tls": {
        "enabled": true,
        "server_name": "$(json_escape "$sni")",
        "certificate_path": "$(json_escape "$cert")",
        "key_path": "$(json_escape "$key")"
      }
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ]
}
EOF
    "$(pdir anytls)/sing-box" check -c "$(pdir anytls)/config.json" >/dev/null \
        || die "sing-box AnyTLS 配置检查失败"
}

anytls_configure_legacy() {
    local port="$1" pass="$2"
    local padding="${PD_OPT_ANYTLS_PADDING}"
    local sni="${PD_OPT_ANYTLS_SNI}"
    case "$padding" in standard|deep|fixed|none|default|auto) ;; *) die "PD_ANYTLS_PADDING 无效: $padding" ;; esac
    [ "$padding" = "standard" ] || [ "$padding" = "default" ] || [ "$padding" = "auto" ] || warn "当前 anytls-server 未启用预设填充参数，PD_ANYTLS_PADDING=$padding 已忽略"
    [ -z "$sni" ] || validate_hostname "$sni" "PD_ANYTLS_SNI"
    printf '%s
' "anytls-go" | atomic_write_file "$(pdir anytls)/.backend" 600
    printf '%s
' "$pass" | atomic_write_file "$(pdir anytls)/.password" 600
    printf '%s
' "server-default" | atomic_write_file "$(pdir anytls)/.padding" 600
    if [ -n "$sni" ]; then
        printf '%s
' "$sni" | atomic_write_file "$(pdir anytls)/.sni" 600
    else
        rm -f "$(pdir anytls)/.sni"
    fi
}

anytls_configure() {
    local port="$1" pass="$2"
    case "$(anytls_backend)" in
        sing-box) anytls_configure_singbox "$port" "$pass" ;;
        anytls-go) anytls_configure_legacy "$port" "$pass" ;;
    esac
}

anytls_service_args() {
    local port="$1"
    case "$(anytls_backend)" in
        sing-box)
            echo "run -c $(pdir anytls)/config.json" ;;
        anytls-go)
            local pass listen_host
            pass=$(cat "$(pdir anytls)/.password" 2>/dev/null || echo "")
            pass=$(systemd_escape_arg "$pass")
            listen_host=$(listen_endpoint "$port")
            echo "-l ${listen_host} -p ${pass}" ;;
    esac
}

anytls_output() {
    local port="$1" pass="$2"
    local backend padding sni domain cert_mode reuse insecure_arg="" surge_extra="" query="" link link6 host4 host6
    backend=$(anytls_backend)
    padding=$(cat "$(pdir anytls)/.padding" 2>/dev/null || echo "standard")
    sni=$(cat "$(pdir anytls)/.sni" 2>/dev/null || echo "")
    domain=$(cat "$(pdir anytls)/.domain" 2>/dev/null || echo "")
    cert_mode=$(cat "$(pdir anytls)/.cert_mode" 2>/dev/null || echo "")
    reuse=$(cat "$(pdir anytls)/.reuse" 2>/dev/null || echo "auto")
    select_output_hosts anytls || return 1
    host4="$OUTPUT_HOST4"; host6="$OUTPUT_HOST6"
    if [ "$backend" = sing-box ]; then
        [ -n "$sni" ] && surge_extra=", sni=${sni}" && query="?sni=$(url_escape "$sni")"
        if [ "$cert_mode" = self-signed ] || [ "${PD_OPT_ANYTLS_SKIP_CERT_VERIFY:-0}" = 1 ]; then
            surge_extra="${surge_extra}, skip-cert-verify=true"
            insecure_arg="${query:+&}insecure=1"
            query="${query:-?}${insecure_arg}"
        fi
        [ "$reuse" = auto ] || surge_extra="${surge_extra}, reuse=${reuse}"
    else
        [ -n "$sni" ] && query="?sni=$(url_escape "$sni")&insecure=1"
        [ -n "$sni" ] && surge_extra=", sni=${sni}, skip-cert-verify=true"
    fi
    link="anytls://${pass}@${host4}:${port}${query}#PD-AnyTLS"
    [ -n "$host6" ] && link6="anytls://${pass}@${host6}:${port}${query}#PD-AnyTLS-IPv6"
    output_header "AnyTLS (${backend})" "$port"
    echo -e "密码:   ${GREEN}${pass}${RESET}"
    echo -e "后端:   ${DIM}${backend}${RESET}"
    echo -e "填充:   ${DIM}${padding}${RESET}"
    [ -n "$domain" ] && echo -e "域名:   ${DIM}${domain}${RESET}"
    [ -n "$sni" ] && echo -e "SNI:    ${DIM}${sni}${RESET}"
    [ -n "$cert_mode" ] && echo -e "证书:   ${DIM}${cert_mode}${RESET}"
    echo ""
    echo -e "${CYAN}[Surge 配置]${RESET}"
    echo -e "${GREEN}Proxy = anytls, $(format_surge_host "$host4"), ${port}, password=${pass}${surge_extra}${RESET}"
    [ -n "$host6" ] && echo -e "${GREEN}Proxy-IPv6 = anytls, $(format_surge_host "$host6"), ${port}, password=${pass}${surge_extra}${RESET}"
    echo ""
    echo -e "${CYAN}[Shadowrocket]${RESET}"
    gen_qr "$link"
    echo ""
    echo -e "${CYAN}[通用链接]${RESET}"
    echo -e "${GREEN}${link}${RESET}"
    [ -n "${link6:-}" ] && echo -e "${GREEN}${link6}${RESET}"
    output_footer
}
# ============================================================
# 统一安装流水线（核心 — 所有协议走同一套流程）
# ============================================================

install_protocol() {
    local proto="$1" key cur_sts=false want_sts=false current_major requested_major
    assert_base_dir_safe || return 1
    key=$(pkey "$proto")
    if state_installed "$key" && [ "$proto" = anytls ] && [ -n "${PD_ANYTLS_BACKEND:-}" ]; then
        local installed_backend desired_backend
        desired_backend="${PD_OPT_ANYTLS_BACKEND:-sing-box}"
        installed_backend=$(state_get anytls backend 2>/dev/null || true)
        [ -n "$installed_backend" ] || installed_backend=$(cat "$(pdir anytls)/.backend" 2>/dev/null || true)
        if [ -z "$installed_backend" ]; then
            if [ -x "$(pdir anytls)/anytls-server" ] && [ ! -x "$(pdir anytls)/sing-box" ]; then
                installed_backend="anytls-go"
            elif [ -x "$(pdir anytls)/sing-box" ]; then
                installed_backend="sing-box"
            else
                installed_backend="unknown"
            fi
        fi
        case "$desired_backend" in sing-box|anytls-go) ;; *) die "PD_ANYTLS_BACKEND 仅支持 sing-box 或 anytls-go，当前: $desired_backend" ;; esac
        if [ "$installed_backend" != unknown ] && [ "$desired_backend" != "$installed_backend" ]; then
            err "AnyTLS 已安装为 ${installed_backend}，当前请求 ${desired_backend}；为避免混合升级，请先执行: sudo pd --uninstall anytls，再重新安装"
            return 1
        fi
    fi
    if state_installed "$key"; then
        if [ "$proto" = snell ]; then
            current_major=$(snell_installed_major) || return 1
            if [ -n "${PD_SNELL_MAJOR:-}" ] || [ -n "${PD_SNELL_VERSION:-}" ]; then
                requested_major="${PD_OPT_SNELL_MAJOR:-$current_major}"
                [ -z "${PD_SNELL_VERSION:-}" ] || requested_major=$(snell_version_major "$PD_SNELL_VERSION")
                [ "$requested_major" = "$current_major" ] \
                    || { err "现有Snell为v${current_major}；安装命令不会覆盖切换协议大版本"; return 1; }
            fi
            [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && cur_sts=true
            case "${PD_SNELL_MODE:-}" in
                "") want_sts="$cur_sts" ;;
                shadowtls) want_sts=true ;;
                standard) want_sts=false ;;
                *) err "PD_SNELL_MODE 仅支持 standard 或 shadowtls"; return 1 ;;
            esac
            if [ "$cur_sts" != "$want_sts" ]; then
                if $want_sts; then
                    snell_enable_shadowtls
                else
                    snell_disable_shadowtls
                fi
                return $?
            fi
        fi
        info "$(pname "$proto") 已安装，保留当前版本和配置。升级请用 pd --upgrade $proto"
        return 0
    fi
    assert_install_target_available "$proto" || return 1
    get_ip || return 1
    transaction_begin "$proto" || { transaction_discard_unstarted; return 1; }
    transaction_run install_protocol_impl "$proto"
}

install_protocol_impl() {
    local proto="$1"
    local name key dir bin svc
    name=$(pname "$proto")
    key=$(pkey "$proto")
    dir=$(pdir "$proto")
    bin=$(pbin "$proto")
    svc=$(psvc "$proto")

    # Snell协议大版本与ShadowTLS是两个独立维度。
    local display_name="$name"
    if [ "$proto" = snell ]; then
        snell_validate_major "$PD_OPT_SNELL_MAJOR" || return 1
        case "$PD_OPT_SNELL_MODE" in standard|shadowtls) ;; *) die "PD_SNELL_MODE仅支持standard或shadowtls" ;; esac
        case "$PD_OPT_SNELL_V6_MODE" in default|unshaped) ;; *) die "PD_SNELL_V6_MODE仅支持default或unshaped" ;; esac
        display_name="Snell v${PD_OPT_SNELL_MAJOR}"
        [ "$PD_OPT_SNELL_MODE" = shadowtls ] && display_name+=" + ShadowTLS"
    fi
    if [ "$proto" = anytls ]; then
        display_name="AnyTLS ($(anytls_backend))"
    fi
    title "安装 $display_name"

    if [ "$proto" = snell ]; then
        local snell_shadowtls_enabled=0
        [ "$PD_OPT_SNELL_MODE" = shadowtls ] && snell_shadowtls_enabled=1
        prepare_snell_listen_family "$PD_OPT_SNELL_MAJOR" "$snell_shadowtls_enabled"
    else
        prepare_listen_family
    fi
    require_public_endpoint
    install_deps "$proto"
    if [ "$proto" = vless ]; then vless_prepare_install || return 1; fi
    install_qrencode
    check_disk "$(pdisk "$proto")"
    if [ "$proto" = "hy2" ] && [ -n "${PD_OPT_HY2_HOP_RANGE:-}" ]; then
        validate_hy2_hop
    fi

    local port port_var
    port_var=$(port_var_name "$proto")
    if [ -n "${!port_var:-}" ]; then
        port="${!port_var}"
        validate_port "$port" "$port_var"
        if state_port_range_conflict "$port" "$port" "$key"; then
            die "端口 $port 已被其它已安装 PD 协议使用，请更换 $port_var"
        fi
        if port_in_use "$port"; then
            die "端口 $port 已被系统占用，请更换 $port_var"
        fi
        info "端口(手动): $port"
    else
        if [ "$proto" = "hy2" ]; then
            validate_hy2_hop
            if [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null; then
                port=$(rand_port_range "$PD_OPT_HY2_HOP")
            else
                port=$(rand_port)
            fi
        else
            port=$(rand_port)
        fi
        info "端口(自动): $port"
    fi
    if [ "$proto" = "hy2" ]; then
        validate_hy2_hop
        [ $((port + PD_OPT_HY2_HOP - 1)) -le 65535 ] || die "HY2 跳跃端口超过 65535，请降低 ${port_var} 或 PD_HY2_HOP"
        if [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null && state_port_range_conflict "$port" "$((port + PD_OPT_HY2_HOP - 1))" "$key"; then
            die "HY2 跳跃端口范围 ${port}-$((port + PD_OPT_HY2_HOP - 1)) 与其它已安装 PD 协议端口冲突"
        fi
        if [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null; then
            local busy_port
            busy_port=$(system_port_range_conflict "$port" "$((port + PD_OPT_HY2_HOP - 1))" || true)
            [ -z "$busy_port" ] || die "HY2 跳跃端口范围 ${port}-$((port + PD_OPT_HY2_HOP - 1)) 中的端口 $busy_port 已被系统占用"
        fi
    fi

    local pass
    pass=$(rand_pass)
    # VLESS 需要标准 UUID 格式，不能是 base64
    [ "$proto" = "vless" ] && pass=$(gen_uuid)

    local ver=""
    if [ "$proto" = snell ]; then
        step "获取Snell v${PD_OPT_SNELL_MAJOR}版本..."
        ver=$(snell_get_version "$PD_OPT_SNELL_MAJOR") \
            || die "Snell v${PD_OPT_SNELL_MAJOR}版本检测失败，已停止安装"
        require_version "$ver" "Snell v${PD_OPT_SNELL_MAJOR}"
        info "版本: $ver"
        snell_download "$ver"
    elif declare -f "${proto}_get_version" >/dev/null 2>&1; then
        step "获取版本..."
        if ! ver=$("${proto}_get_version"); then
            die "$(pname "$proto") 版本检测失败，已停止安装"
        fi
        require_version "$ver" "$(pname "$proto")"
        info "版本: $ver"
        "${proto}_download" "$ver"
    fi

    step "写入配置..."
    local snell_runtime_mode="" snell_restore_mode=""
    if [ "$proto" = snell ] && [ "$PD_OPT_SNELL_MAJOR" = 6 ]; then
        snell_restore_mode="$PD_OPT_SNELL_V6_MODE"
        snell_runtime_mode="$snell_restore_mode"
        [ "$PD_OPT_SNELL_MODE" = shadowtls ] && snell_runtime_mode=unshaped
    fi
    if [ "$proto" = "snell" ] && [ "$PD_OPT_SNELL_MODE" = "shadowtls" ]; then
        # ShadowTLS模式：Snell仅监听本机内部端口，ShadowTLS接管原公网端口。
        local snell_int=$(( (RANDOM % 15000) + 50000 ))
        local _sni_attempts=0
        while port_in_use "$snell_int"; do
            snell_int=$(( (RANDOM % 15000) + 50000 ))
            _sni_attempts=$((_sni_attempts + 1))
            [ $_sni_attempts -lt 100 ] || die "无法分配Snell内部端口（50000-65000）"
        done
        snell_configure "$snell_int" "$pass" "127.0.0.1" "$snell_runtime_mode"
    elif [ "$proto" = snell ]; then
        snell_configure "$port" "$pass" auto "$snell_runtime_mode"
    else
        "${proto}_configure" "$port" "$pass"
    fi
    printf '%s\n' "PD-proxy owned resource" | atomic_write_file "$dir/.pd-proxy-owned" 600 \
        || die "写入资源所有权标记失败"

    # 在最终写 unit 前再次检查状态和系统监听，关闭选端口后的竞争窗口。
    local final_end="$port"
    [ "$proto" = hy2 ] && [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null && final_end=$((port + PD_OPT_HY2_HOP - 1))
    state_port_range_conflict "$port" "$final_end" "$key" && die "最终端口复检发现状态冲突: ${port}-${final_end}"
    local final_busy
    final_busy=$(system_port_range_conflict "$port" "$final_end" || true)
    [ -z "$final_busy" ] || die "最终端口复检发现端口 $final_busy 已被占用"

    step "注册服务..."
    if [ "$proto" = "hy2" ] && [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null; then
        setup_hy2_hop_rules "$port" "$PD_OPT_HY2_HOP"
        write_hy2_systemd "$svc" "$bin" "$("${proto}_service_args" "$port")"
    else
        write_systemd "$svc" "$bin" "$("${proto}_service_args" "$port")"
    fi
    register_and_start "$svc"

    # 6.5 Snell + ShadowTLS: snell.service 已运行，现在部署 ShadowTLS
    if [ "$proto" = "snell" ] && [ "$PD_OPT_SNELL_MODE" = "shadowtls" ]; then
        snell_shadowtls_configure "$port" "$snell_int"
    fi

    if [ "$proto" = "hy2" ] && [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null; then
        firewall_add "$key" "$port" "$((port + PD_OPT_HY2_HOP - 1))" udp
        state_set "$key" "hop" "$PD_OPT_HY2_HOP"
        [ -n "${PD_OPT_HY2_HOP_RANGE:-}" ] && state_set "$key" "hop_range" "$PD_OPT_HY2_HOP_RANGE"
    else
        firewall_add "$key" "$port" "$port" "$(protocol_transport "$proto")"
        if [ "$proto" = "hy2" ]; then
            state_set "$key" "hop" "0"
            state_set "$key" "hop_range" ""
        fi
    fi
    if [ "$proto" = "snell" ] && [ "$PD_OPT_SNELL_MODE" = "shadowtls" ]; then
        verify_shadowtls_stack "$port" "$snell_int" || die "ShadowTLS 两层传输验证失败"
    elif [ "$proto" = hy2 ] && [ "$PD_OPT_HY2_HOP" -ge 3 ] 2>/dev/null; then
        verify_hy2_hop "$port" "$PD_OPT_HY2_HOP" || die "HY2 hop 传输验证失败"
    else
        verify_port "$port" "$svc" "$(protocol_transport "$proto")" || die "目标服务传输验证失败"
    fi

    local public_service="$svc"
    [ "$proto" = snell ] && [ "$PD_OPT_SNELL_MODE" = shadowtls ] && public_service=shadowtls-snell
    verify_and_record_listen_families "$key" "$port" "$(protocol_transport "$proto")" "$public_service" \
        || die "监听地址族验证失败"

    state_set "$key" "port" "$port"
    state_set "$key" "version" "$ver"
    if [ "$proto" = anytls ]; then
        local anytls_backend_state anytls_cert_mode_state
        anytls_backend_state=$(cat "$(pdir anytls)/.backend" 2>/dev/null || anytls_backend)
        anytls_cert_mode_state=$(cat "$(pdir anytls)/.cert_mode" 2>/dev/null || echo "")
        state_set_fields anytls "backend=${anytls_backend_state}" "cert_mode=${anytls_cert_mode_state}"
    fi
    if [ "$proto" = snell ]; then
        state_set_fields snell \
            "snell_major=$PD_OPT_SNELL_MAJOR" \
            "shadowtls_enabled=$([ "$PD_OPT_SNELL_MODE" = shadowtls ] && echo 1 || echo 0)" \
            "shadowtls_backend_port=$([ "$PD_OPT_SNELL_MODE" = shadowtls ] && echo "$snell_int" || echo '')" \
            "snell_mode=$snell_runtime_mode" \
            "snell_mode_before_shadowtls=$snell_restore_mode"
    fi
    state_set "$key" "status" "installed"

    "${proto}_output" "$port" "$pass"

}

uninstall_protocol() {
    local proto="$1" key
    key=$(pkey "$proto")
    if ! state_installed "$key"; then
        warn "$(pname "$proto") 未安装"
        return 0
    fi
    transaction_begin "$proto" || { transaction_discard_unstarted; return 1; }
    transaction_run uninstall_protocol_impl "$proto"
}

uninstall_protocol_impl() {
    local proto="$1"
    local key=$(pkey "$proto")
    local svc=$(psvc "$proto")

    info "卸载 $(pname "$proto") ..."
    assert_owned_resources_safe "$proto" || return 1

    local port
    port=$(state_get "$key" "port")

    systemctl is-active --quiet "$svc" 2>/dev/null && systemctl stop "$svc"
    systemctl is-enabled --quiet "$svc" 2>/dev/null && systemctl disable "$svc" >/dev/null
    local unit="$SYSTEMD_DIR/${svc}.service"
    [ ! -e "$unit" ] || { unit_is_pd_owned "$unit" || die "拒绝删除所有权未知的 unit: $unit"; rm -f "$unit"; }

    # Snell ShadowTLS 额外清理
    if [ "$proto" = "snell" ]; then
        local tls_svc="shadowtls-snell"
        local tls_unit="$SYSTEMD_DIR/${tls_svc}.service"
        systemctl is-active --quiet "$tls_svc" 2>/dev/null && systemctl stop "$tls_svc"
        systemctl is-enabled --quiet "$tls_svc" 2>/dev/null && systemctl disable "$tls_svc" >/dev/null
        [ ! -e "$tls_unit" ] || { unit_is_pd_owned "$tls_unit" || die "拒绝删除所有权未知的 unit: $tls_unit"; rm -f "$tls_unit"; }
        [ ! -L /opt/shadowtls ] || die "拒绝递归删除符号链接 /opt/shadowtls"
        [ ! -e /opt/shadowtls ] || [ -f /opt/shadowtls/.pd-proxy-owned ] \
            || die "ShadowTLS 目录缺少所有权标记，拒绝删除"
        [ ! -e /opt/shadowtls ] || rm -rf /opt/shadowtls
    fi

    systemctl daemon-reload
    systemctl reset-failed "${svc}.service" 2>/dev/null || true

    if [ "$proto" = "hy2" ]; then
        local listen_line
        listen_line=$(grep 'listen:' "$(pdir hy2)/config.yaml" 2>/dev/null || echo "")
        local hop_count
        hop_count=$(state_get "$key" "hop")
        [ -n "$hop_count" ] || hop_count=$(echo "$listen_line" | tr ',' '\n' | wc -l | tr -d ' \n')
        if [ "$hop_count" -ge 2 ] 2>/dev/null || [ -e "$SYSTEMD_DIR/pd-hy2-hop.service" ] || [ -L "$SYSTEMD_DIR/pd-hy2-hop.service" ]; then
            firewall_remove_owned "$key"
            clear_hy2_hop_rules
        else
            firewall_remove_owned "$key"
        fi
    else
        firewall_remove_owned "$key"
    fi
    [ ! -L "$(pdir "$proto")" ] || die "拒绝递归删除符号链接: $(pdir "$proto")"
    [ ! -e "$(pdir "$proto")" ] || rm -rf "$(pdir "$proto")"
    state_del "$key"
    info "$(pname "$proto") 已卸载"
}

# ============================================================
# 协议升级 / 重启 / 纯配置
# ============================================================

# 将版本查询与写操作分开。交互菜单保存用户看到的结果，写锁内再次核对。
UPDATE_COMPONENTS=(manager snell shadowtls hy2 vless anytls)

update_component_name() {
    case "$1" in
        manager) echo "PD 管理脚本" ;;
        vless) echo "VLESS Reality (Xray)" ;;
        *) pname "$1" ;;
    esac
}

update_channel() {
    case "$1" in
        *rc*) echo RC ;;
        *b*) echo Beta ;;
        *) echo 正式版 ;;
    esac
}

inspect_update() {
    local component="$1" major backend="" candidate label="" unit dir bin
    UPDATE_NAME=$(update_component_name "$component")
    UPDATE_CURRENT=""
    UPDATE_TARGET=""
    UPDATE_CHANNEL=""
    UPDATE_STATUS=error
    UPDATE_HINT="本地版本无法确认"
    if [ "$component" = manager ]; then
        UPDATE_CURRENT="$VERSION"
    else
        if [ -L "$STATE_FILE" ] || { [ -e "$STATE_FILE" ] && [ ! -r "$STATE_FILE" ]; }; then
            UPDATE_HINT="状态不可读，请用 sudo pd --check-update"
            return 1
        fi
        if ! state_installed "$(pkey "$component")"; then
            UPDATE_STATUS=absent
            return 0
        fi
        if [ "$component" = shadowtls ]; then
            unit="$SYSTEMD_DIR/shadowtls-snell.service"
            dir=$(pdir shadowtls)
            if [ ! -e "$unit" ] && [ ! -L "$unit" ]; then
                UPDATE_STATUS=absent
                return 0
            fi
            UPDATE_HINT="无法核实 ShadowTLS 服务或版本"
            unit_is_pd_owned "$unit" && [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
            bin=$(pbin shadowtls) || return 1
            [ "$(awk '/^ExecStart=/ { sub(/^ExecStart=/, ""); print $1 }' "$unit")" = "$bin" ] || return 1
            [ -O "$bin" ] && [ ! -L "$dir/.pd-proxy-owned" ] || return 1
            if [ -e "$dir/.pd-proxy-owned" ]; then
                [ -f "$dir/.pd-proxy-owned" ] && grep -Fxq 'PD-proxy owned resource' "$dir/.pd-proxy-owned" || return 1
            fi
            UPDATE_CURRENT=$(shadowtls_installed_version "$bin") || return 1
        else
            UPDATE_CURRENT=$(state_get "$(pkey "$component")" version) || return 1
        fi
    fi
    if ! valid_update_version "$UPDATE_CURRENT"; then UPDATE_CURRENT=""; return 1; fi

    UPDATE_HINT="版本查询失败，请检查网络或更新源"
    case "$component" in
        manager) candidate=$(manager_latest_version) || return 1 ;;
        snell)
            major=$(snell_installed_major) || return 1
            UPDATE_NAME="Snell v$major"
            if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then UPDATE_NAME+="（已启用 ShadowTLS）"; fi
            [ "$(snell_version_major "$UPDATE_CURRENT")" = "$major" ] || {
                UPDATE_HINT="本机 Snell 大版本记录不一致"; return 1
            }
            candidate=$(snell_get_version "$major" check) || return 1
            case "$candidate" in
                *" Beta"|*" RC"|*" 正式版") label="${candidate##* }"; candidate="${candidate% *}" ;;
            esac
            if [ "$major" = 6 ] && [ -z "$label" ] && [[ "$candidate" =~ ^v6\.[0-9]+\.[0-9]+$ ]]; then
                label="发布类型待确认"
            fi
            [[ "$candidate" = "v$major."* ]] || return 1 ;;
        anytls|hy2|vless|shadowtls)
            if [ "$component" = anytls ]; then
                backend=$(anytls_backend) || return 1
                UPDATE_NAME="AnyTLS ($backend)"
            fi
            candidate=$("${component}_get_version") || {
                UPDATE_HINT="版本查询失败，$(release_failure_hint "$?" "$component")"
                return 1
            } ;;
        *) return 1 ;;
    esac
    valid_update_version "$candidate" || return 1
    UPDATE_TARGET="$candidate"
    UPDATE_CHANNEL="${label:-$(update_channel "$candidate")}"
    if [ "$component" = manager ]; then UPDATE_CHANNEL="管理脚本"; fi
    UPDATE_STATUS=$(update_version_order "$UPDATE_CURRENT" "$candidate") || return 1
    if { [ "$component" = snell ] && [ -n "${PD_SNELL_VERSION:-}" ]; } ||
       { [ "$component" = anytls ] && [ "$backend" = sing-box ] && [ -n "${PD_OPT_ANYTLS_SINGBOX_VERSION:-}" ]; }; then
        UPDATE_CHANNEL+=" · 指定版本"
    fi
    UPDATE_HINT=""
}

display_update() {
    local current="${UPDATE_CURRENT#v}" target="${UPDATE_TARGET#v}"
    printf '%s' "$UPDATE_NAME"
    [ -z "$current" ] || printf '  v%s' "$current"
    case "$UPDATE_STATUS" in
        absent) printf '  未安装\n' ;;
        newer) printf ' → v%s  %s · 可更新\n' "$target" "$UPDATE_CHANNEL" ;;
        same) printf '  %s · 无需更新\n' "$UPDATE_CHANNEL" ;;
        older) printf '  目标 v%s 较旧，拒绝降级\n' "$target" ;;
        *) printf '  %s\n' "$UPDATE_HINT" ;;
    esac
}

ui_update_row() {
    local index="$1" name="${UPDATE_NAME/（已启用 ShadowTLS）/ + ShadowTLS}" label color detail="" channel="" width
    [ -z "$UPDATE_CURRENT" ] || detail="v${UPDATE_CURRENT#v}"
    case "$UPDATE_STATUS" in
        newer) label=可更新; color=$GREEN; detail+=" → v${UPDATE_TARGET#v}" ;;
        same) label=无需更新; color=$DIM ;;
        absent) label=未安装; color=$DIM ;;
        older) label=拒绝降级; color=$YELLOW; detail+="  目标 v${UPDATE_TARGET#v}" ;;
        *) label=查询失败; color=$RED ;;
    esac
    if [ "$UPDATE_STATUS" = newer ]; then
        ui_item "$index" "$name"
    else
        printf '      %s' "$name"
    fi
    ui_pad "$name" 22
    printf '%b%s%b' "$color" "$label" "$RESET"
    if [ -n "$detail" ]; then
        case "$UPDATE_CHANNEL" in ''|管理脚本) ;; *) channel="  $UPDATE_CHANNEL" ;; esac
        width=$(ui_cells "$detail$channel")
        if [ "$UI_WIDE" = 1 ] && [ "$((38 + width))" -le "$UI_COLS" ]; then
            ui_pad "$label" 10
        else
            printf '\n      '
        fi
        printf '%s' "$detail"
        if [ -n "$channel" ]; then
            if [ "$((6 + width))" -gt "$UI_COLS" ]; then printf '\n    '; fi
            printf '%b%s%b' "$DIM" "$channel" "$RESET"
        fi
    fi
    if [ "$UPDATE_STATUS" = error ]; then
        local hint="${UPDATE_HINT#版本查询失败，}"
        if [ "$UI_WIDE" = 0 ] && [[ "$hint" = *，* ]]; then
            printf '\n      %s\n      %s' "${hint%%，*}" "${hint#*，}"
        else
            printf '\n      %s' "$hint"
        fi
    fi
    printf '\n'
}

check_updates() {
    local component index=2 failed=0 _PD_VERSION_QUERY=1
    if [ "${1:-}" = menu ]; then ui_page '更新中心'; else title "更新中心 · 检查版本"; fi
    for component in "${UPDATE_COMPONENTS[@]}"; do
        inspect_update "$component" 2>/dev/null || failed=1
        if [ "${1:-}" = menu ]; then
            update_choices[$index]="$component"
            update_offers[$index]=""
            if [ "$UPDATE_STATUS" = newer ]; then
                update_offers[$index]="$UPDATE_CURRENT|$UPDATE_TARGET|$UPDATE_CHANNEL|$UPDATE_NAME"
            fi
            update_rows[$index]=$(ui_update_row "$index")
            printf '%s\n' "${update_rows[$index]}"
        else
            display_update
            if [ "$UPDATE_STATUS" = newer ]; then
                case "$component" in
                    manager) echo '  更新菜单和脚本    sudo pd --update' ;;
                    *) printf '  升级此服务端      sudo pd --upgrade %s\n' "$component" ;;
                esac
            fi
        fi
        index=$((index + 1))
    done
    return "$failed"
}

# 更新日志只保留最近 50 次成功切换，无命令参数、下载地址或配置内容。
record_update() {
    local component="$1" before="$2" after="$3" stamp previous="" file="$BASE_DIR/update-history"
    valid_update_version "$before" && valid_update_version "$after" || return 0
    if [ -L "$file" ] || { [ -e "$file" ] && { [ ! -f "$file" ] || [ "$(head -n 1 "$file")" != '# PD-proxy update history' ]; }; }; then
        warn "更新成功，历史文件所有权无法确认，已跳过记录"
        return 0
    fi
    if [ -f "$file" ]; then
        previous=$(sed -n '2,50p' "$file") || { warn "读取更新历史失败"; return 0; }
    fi
    stamp=$(date -u '+%Y-%m-%dT%H:%M:%SZ') || return 0
    {
        echo '# PD-proxy update history'
        printf '%s %s %s %s\n' "$stamp" "$component" "${before#v}" "${after#v}"
        if [ -n "$previous" ]; then printf '%s\n' "$previous"; fi
    } | atomic_write_file "$file" 600 || warn "更新成功，历史记录写入失败"
    return 0
}

show_update_history() {
    local file="$BASE_DIR/update-history" stamp component before after extra shown=0
    if [ -f "$file" ] && [ ! -L "$file" ] && [ -r "$file" ]; then
        while read -r stamp component before after extra; do
            [[ "$stamp" =~ ^[0-9-]+T[0-9:]+Z$ ]] && [ -z "$extra" ] || continue
            case "$component" in manager|snell|shadowtls|hy2|vless|anytls) ;; *) continue ;; esac
            valid_update_version "$before" && valid_update_version "$after" || continue
            if [ "${2:-}" = panel ]; then
                printf '  %b%s %s UTC%b\n  %s  v%s → v%s\n' "$DIM" "${stamp%%T*}" "${stamp:11:5}" "$RESET" \
                    "$(update_component_name "$component")" "$before" "$after"
            else
                printf '%s  %s  v%s → v%s\n' "$stamp" "$(update_component_name "$component")" "$before" "$after"
            fi
            shown=$((shown + 1))
            [ "$shown" -lt "${1:-50}" ] || break
        done < "$file"
    fi
    if [ "$shown" = 0 ]; then echo '  暂无成功更新记录'; fi
}

upgrade_protocol() {
    local proto="$1" expected="${2:-}" bin staged replacement rc
    case "$proto" in snell|shadowtls|hy2|vless|anytls) ;; *) return 1 ;; esac
    inspect_update "$proto" || { err "${UPDATE_NAME}：${UPDATE_HINT}"; return 1; }
    display_update
    case "$UPDATE_STATUS" in
        same) return 0 ;;
        newer) ;;
        *) return 1 ;;
    esac
    if [ -n "$expected" ] && [ "$expected" != "$UPDATE_CURRENT|$UPDATE_TARGET|$UPDATE_CHANNEL|$UPDATE_NAME" ]; then
        err "版本或后端已变化，请重新检查并确认"
        return 1
    fi
    bin=$(pbin "$proto") || return 1
    [ -f "$bin" ] && [ ! -L "$bin" ] || { err "旧二进制缺失或不是普通文件"; return 1; }
    [ ! -e "$bin.bak" ] && [ ! -L "$bin.bak" ] || { err "发现陈旧备份，拒绝升级: $bin.bak"; return 1; }
    check_disk "$(pdisk "$proto")"
    mktemp_dir_pd staged
    stage_protocol_binary "$proto" "$UPDATE_TARGET" "$staged/candidate" \
        || { err "候选程序下载或校验失败，保留当前服务"; return 1; }
    if [ "$proto" = vless ]; then
        vless_test_config "$staged/candidate" "$(pdir vless)/config.json" || return 1
    fi
    if [ "$proto" = shadowtls ]; then
        systemctl is-active --quiet snell || { err "独立升级 ShadowTLS 需要 Snell 已在运行"; return 1; }
    fi

    # 在停服前完成备份和跨文件系统复制。最终切换只需同目录重命名。
    transaction_begin "$proto" || { transaction_discard_unstarted; return 1; }
    replacement=$(mktemp "${bin}.new.XXXXXX") || { transaction_discard_unstarted; return 1; }
    _PD_TMPFILES+=("$replacement")
    if ! cp -p "$staged/candidate" "$replacement" || [ ! -x "$replacement" ]; then
        transaction_discard_unstarted
        err "候选程序暂存失败，保留当前服务"
        return 1
    fi
    transaction_run upgrade_protocol_impl "$proto" "$bin" "$replacement" "$UPDATE_TARGET"
    rc=$?
    [ "$rc" = 0 ] || return "$rc"
    record_update "$proto" "$UPDATE_CURRENT" "$UPDATE_TARGET"
    info "$UPDATE_NAME 已升级至 v${UPDATE_TARGET#v}"
}

upgrade_protocol_impl() {
    local proto="$1" bin="$2" replacement="$3" ver="$4" key svc port hop=0
    local was_active=false has_shadow=false shadow_active=false hop_active=false hop_enabled=false
    key=$(pkey "$proto")
    svc=$(psvc "$proto")
    systemctl is-active --quiet "$svc" 2>/dev/null && was_active=true
    if [ "$proto" = snell ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        has_shadow=true
        systemctl is-active --quiet shadowtls-snell 2>/dev/null && shadow_active=true
        if $shadow_active; then systemctl stop shadowtls-snell || die "停止 ShadowTLS 失败"; fi
    elif [ "$proto" = hy2 ]; then
        hy2_hop_preflight || die "HY2 跳跃规则复核失败"
        hop=$(state_get "$key" hop)
        if [ "${hop:-0}" -ge 3 ] 2>/dev/null; then
            port=$(state_get "$key" port)
            systemctl is-active --quiet pd-hy2-hop 2>/dev/null && hop_active=true
            systemctl is-enabled --quiet pd-hy2-hop 2>/dev/null && hop_enabled=true
        fi
    fi
    if $was_active; then systemctl stop "$svc" || die "停止 $svc 失败"; fi
    mv -f "$replacement" "$bin" || die "切换候选版本失败"
    systemctl start "$svc" || die "候选版本启动失败: journalctl -u $svc -n 20"
    if $has_shadow; then
        systemctl start shadowtls-snell || die "恢复 ShadowTLS 失败"
    elif [ "${hop:-0}" -ge 3 ] 2>/dev/null; then
        setup_hy2_hop_rules "$port" "$hop" || die "HY2 跳跃规则加载失败"
    fi

    if [ "$proto" = shadowtls ]; then
        verify_running_protocol snell verify_only || die "ShadowTLS 双层或监听地址族验证失败"
    else
        verify_running_protocol "$proto" || die "候选版本服务或监听地址族验证失败"
        state_set "$key" version "$ver" || die "记录升级版本失败"
        if [ "$proto" = snell ]; then
            state_set snell snell_major "$(snell_version_major "$ver")" || die "记录 Snell 大版本失败"
        fi
    fi
    if $has_shadow && ! $shadow_active; then
        systemctl stop shadowtls-snell || die "恢复 ShadowTLS 原停止状态失败"
    fi
    if ! $was_active; then systemctl stop "$svc" || die "恢复原停止状态失败"; fi
    if [ "${hop:-0}" -ge 3 ] 2>/dev/null; then
        if ! $hop_active; then systemctl stop pd-hy2-hop || die "恢复 HY2 hop 原停止状态失败"; fi
        if ! $hop_enabled; then systemctl disable pd-hy2-hop >/dev/null || die "恢复 HY2 hop 原禁用状态失败"; fi
    fi
}

restart_service() {
    local proto="$1"
    local key=$(pkey "$proto")
    local svc=$(psvc "$proto")

    if ! state_installed "$key"; then
        die "$(pname "$proto") 未安装"
    fi
    [ "$proto" != hy2 ] || hy2_hop_preflight || return 1
    info "重启 $(pname "$proto") ..."
    systemctl restart "$svc" || die "重启失败: journalctl -u $svc -n 20"
    # Snell + ShadowTLS: Requires= 只传播 stop 不传播 start
    if [ "$proto" = "snell" ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        systemctl restart shadowtls-snell || die "ShadowTLS 重启失败: journalctl -u shadowtls-snell -n 20"
    fi
    if [ "$proto" = "hy2" ]; then
        local port hop
        port=$(state_get "$key" "port")
        hop=$(state_get "$key" "hop")
        if [ "${hop:-0}" -ge 3 ] 2>/dev/null; then
            setup_hy2_hop_rules "$port" "$hop" || die "HY2 跳跃规则恢复失败"
        fi
    fi
    verify_running_protocol "$proto" || die "重启后服务验证失败"
    info "$(pname "$proto") 已重启"
}

stop_service() {
    local proto="$1"
    local key=$(pkey "$proto")
    local svc=$(psvc "$proto")
    local failed=0 shadowtls=false

    if ! state_installed "$key"; then
        die "$(pname "$proto") 未安装"
    fi
    info "停止 $(pname "$proto") ..."
    if [ "$proto" = "snell" ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        shadowtls=true
        systemctl stop shadowtls-snell || { err "ShadowTLS 停止失败"; failed=1; }
    fi
    if [ "$proto" = "hy2" ]; then
        clear_hy2_hop_rules || return 1
    fi
    systemctl stop "$svc" || { err "$(pname "$proto") 停止失败"; failed=1; }
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
        err "服务 $svc 停止后仍处于 active 状态"
        failed=1
    fi
    if $shadowtls && systemctl is-active --quiet shadowtls-snell 2>/dev/null; then
        err "服务 shadowtls-snell 停止后仍处于 active 状态"
        failed=1
    fi
    if [ "$proto" = hy2 ] && systemctl is-active --quiet pd-hy2-hop 2>/dev/null; then
        err "服务 pd-hy2-hop 停止后仍处于 active 状态"
        failed=1
    fi
    [ "$failed" -eq 0 ] || return 1
    info "$(pname "$proto") 已停止"
}

start_service() {
    local proto="$1"
    local key=$(pkey "$proto")
    local svc=$(psvc "$proto")

    if ! state_installed "$key"; then
        die "$(pname "$proto") 未安装"
    fi
    [ "$proto" != hy2 ] || hy2_hop_preflight || return 1
    info "启动 $(pname "$proto") ..."
    systemctl start "$svc" || die "启动失败: journalctl -u $svc -n 20"
    # Snell + ShadowTLS: Requires= 只传播 stop 不传播 start
    if [ "$proto" = "snell" ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        systemctl start shadowtls-snell || die "ShadowTLS 启动失败: journalctl -u shadowtls-snell -n 20"
    fi
    if [ "$proto" = "hy2" ]; then
        local port hop
        port=$(state_get "$key" "port")
        hop=$(state_get "$key" "hop")
        if [ "${hop:-0}" -ge 3 ] 2>/dev/null; then
            setup_hy2_hop_rules "$port" "$hop" || die "HY2 跳跃规则恢复失败"
        fi
    fi
    verify_running_protocol "$proto" || die "启动后服务验证失败"
    info "$(pname "$proto") 已启动"
}

show_log() {
    local proto="$1"
    local key=$(pkey "$proto")
    local svc=$(psvc "$proto")

    if ! state_installed "$key"; then
        die "$(pname "$proto") 未安装"
    fi
    if [ "$proto" = snell ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        journalctl -u snell -u shadowtls-snell -n 100 --no-pager 2>/dev/null || warn "无法读取 Snell/ShadowTLS 日志"
    else
        journalctl -u "$svc" -n 50 --no-pager 2>/dev/null || warn "无法读取日志"
    fi
}

show_config_only() {
    local proto="$1"
    local key=$(pkey "$proto")
    if ! state_installed "$key"; then
        die "$(pname "$proto") 未安装"
    fi

    local port=$(state_get "$key" "port")
    [[ "$port" =~ ^[0-9]+$ ]] || { err "协议端口状态无效，拒绝生成配置"; return 1; }
    case $proto in
        snell)
            local psk tls_pass tls_sni tls_proto major mode="" mode_arg=""
            psk=$(conf_value "psk" "$(pdir snell)/snell.conf" || echo "")
            [ -n "$psk" ] || { err "Snell PSK 缺失，拒绝生成配置"; return 1; }
            major=$(snell_installed_major) || { err "Snell大版本状态无效"; return 1; }
            if [ "$major" = 6 ]; then
                mode=$(snell_current_mode)
                case "$mode" in default|unshaped|unsafe-raw) ;; *) mode=$(state_get snell snell_mode 2>/dev/null || echo default) ;; esac
                case "$mode" in default|unshaped|unsafe-raw) ;; *) mode=default ;; esac
                mode_arg=", mode=${mode}"
            fi
            local host4 host6
            select_output_hosts snell || return 1
            host4="$OUTPUT_HOST4"; host6="$OUTPUT_HOST6"
            local tls_values=""
            tls_values=$(snell_shadowtls_unit_values 2>/dev/null || true)
            if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && [ -z "$tls_values" ]; then
                err "ShadowTLS 凭据缺失，拒绝生成配置"
                return 1
            fi
            if [ -n "$tls_values" ]; then
                tls_pass=$(printf '%s\n' "$tls_values" | sed -n '1p')
                tls_sni=$(printf '%s\n' "$tls_values" | sed -n '2p')
                tls_proto=$(printf '%s\n' "$tls_values" | sed -n '3p')
                [ -n "$tls_proto" ] || tls_proto="2"
                echo "Proxy = snell, $(format_surge_host "$host4"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, shadow-tls-password=${tls_pass}, shadow-tls-sni=${tls_sni%:*}, shadow-tls-version=${tls_proto}"
                [ -n "$host6" ] && echo "Proxy-IPv6 = snell, $(format_surge_host "$host6"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, shadow-tls-password=${tls_pass}, shadow-tls-sni=${tls_sni%:*}, shadow-tls-version=${tls_proto}"
            else
                echo "Proxy = snell, $(format_surge_host "$host4"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, tfo=true"
                [ -n "$host6" ] && echo "Proxy-IPv6 = snell, $(format_surge_host "$host6"), ${port}, psk=${psk}, version=${major}${mode_arg}, reuse=true, tfo=true"
            fi ;;
        hy2)
            local pass hop host4 host6
            pass=$(yaml_value "password" "$(pdir hy2)/config.yaml" || echo "")
            [ -n "$pass" ] || { err "Hysteria2 密码缺失，拒绝生成配置"; return 1; }
            hop=$(state_get "$key" "hop")
            select_output_hosts hy2 || return 1
            host4="$OUTPUT_HOST4"; host6="$OUTPUT_HOST6"
            if [ "$hop" -ge 3 ] 2>/dev/null; then
                local last_port=$((port + hop - 1))
                echo "Proxy = hysteria2, $(format_surge_host "$host4"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true, port-hopping=${port}-${last_port}"
                [ -n "$host6" ] && echo "Proxy-IPv6 = hysteria2, $(format_surge_host "$host6"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true, port-hopping=${port}-${last_port}"
                echo ""
                echo "# Shadowrocket: hysteria2://${pass}@${host4}:${port}-${last_port}?sni=www.bing.com&insecure=1#PD-HY2"
                [ -n "$host6" ] && echo "# Shadowrocket-IPv6: hysteria2://${pass}@${host6}:${port}-${last_port}?sni=www.bing.com&insecure=1#PD-HY2-IPv6"
            else
                echo "Proxy = hysteria2, $(format_surge_host "$host4"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true"
                [ -n "$host6" ] && echo "Proxy-IPv6 = hysteria2, $(format_surge_host "$host6"), ${port}, password=${pass}, sni=www.bing.com, skip-cert-verify=true"
                echo ""
                echo "# Shadowrocket: hysteria2://${pass}@${host4}:${port}?sni=www.bing.com&insecure=1#PD-HY2"
                [ -n "$host6" ] && echo "# Shadowrocket-IPv6: hysteria2://${pass}@${host6}:${port}?sni=www.bing.com&insecure=1#PD-HY2-IPv6"
            fi ;;
        vless)
            local uuid
            uuid=$(json_value "id" "$(pdir vless)/config.json" || true)
            vless_output "$port" "$uuid" plain || return 1 ;;
        anytls)
            local pass backend padding sni domain cert_mode reuse host4 host6 query="" surge_extra=""
            pass=$(cat "$(pdir anytls)/.password" 2>/dev/null || echo "")
            [ -n "$pass" ] || { err "AnyTLS 密码缺失，拒绝生成配置"; return 1; }
            backend=$(anytls_backend)
            padding=$(cat "$(pdir anytls)/.padding" 2>/dev/null || echo "standard")
            sni=$(cat "$(pdir anytls)/.sni" 2>/dev/null || echo "")
            domain=$(cat "$(pdir anytls)/.domain" 2>/dev/null || echo "")
            cert_mode=$(cat "$(pdir anytls)/.cert_mode" 2>/dev/null || echo "")
            reuse=$(cat "$(pdir anytls)/.reuse" 2>/dev/null || echo "auto")
            select_output_hosts anytls || return 1
            host4="$OUTPUT_HOST4"; host6="$OUTPUT_HOST6"
            if [ "$backend" = sing-box ]; then
                [ -n "$sni" ] && surge_extra=", sni=${sni}" && query="?sni=$(url_escape "$sni")"
                if [ "$cert_mode" = self-signed ]; then surge_extra="${surge_extra}, skip-cert-verify=true"; query="${query:-?}${query:+&}insecure=1"; fi
                [ "$reuse" = auto ] || surge_extra="${surge_extra}, reuse=${reuse}"
            else
                [ -n "$sni" ] && surge_extra=", sni=${sni}, skip-cert-verify=true" && query="?sni=$(url_escape "$sni")&insecure=1"
            fi
            echo "Proxy = anytls, $(format_surge_host "$host4"), ${port}, password=${pass}${surge_extra}"
            [ -n "$host6" ] && echo "Proxy-IPv6 = anytls, $(format_surge_host "$host6"), ${port}, password=${pass}${surge_extra}"
            echo ""
            echo "# Shadowrocket: anytls://${pass}@${host4}:${port}${query}#PD-AnyTLS"
            [ -n "$host6" ] && echo "# Shadowrocket-IPv6: anytls://${pass}@${host6}:${port}${query}#PD-AnyTLS-IPv6" ;;
    esac
    return 0
}

# ============================================================
# 状态 & 配置查看
# ============================================================

ui_service_state() {
    local service="$1" state color label cells=6
    if [ -n "$service" ]; then
        state=$(systemctl is-active "$service" 2>/dev/null || true)
    else
        state=absent
    fi
    case "$state" in
        active) color=$GREEN; label=运行中 ;;
        inactive) color=$YELLOW; label=已停止 ;;
        failed) color=$RED; label=异常; cells=4 ;;
        activating|deactivating|reloading) color=$YELLOW; label=切换中 ;;
        absent) color=$DIM; label=未安装 ;;
        *) color=$YELLOW; label=状态未知; cells=8 ;;
    esac
    printf '%b%s%b' "$color" "$label" "$RESET"
    if [ "${2:-}" = column ]; then printf '%*s' "$((12 - cells))" ''; fi
}

ui_panel_header() {
    local os="${OS_PRETTY:-未知系统}" arch="${ARCH:-}" memory="${MEM_AVAIL:-未知}"
    printf '\n  %b PD-proxy %b   %b管理脚本 v%s%b\n' "$UI_BADGE" "$RESET" "$BOLD" "$VERSION" "$RESET"
    os=${os%% (*}
    printf '  %b%s%s' "$DIM" "$os" "${arch:+  /  $arch}"
    if [ "$UI_WIDE" = 1 ]; then printf '  /  '; else printf '\n  '; fi
    printf '可用内存 %s MB%b\n' "$memory" "$RESET"
    ui_section '服务概览'
    if [ "$UI_WIDE" = 1 ]; then
        printf '  %b协议              状态        端口     服务端版本%b\n' "$DIM" "$RESET"
    fi
}

ui_panel_row() {
    local name="$1" svc="$2" port="$3" ver="$4" style="$BOLD"
    [ -n "$svc" ] || style=$DIM
    printf '  %b%-18s%b' "$style" "$name" "$RESET"
    if [ "$UI_WIDE" = 1 ]; then
        ui_service_state "$svc" column
        printf '%-9s%s\n' "${port:--}" "${ver:--}"
    else
        ui_service_state "$svc"
        printf '\n'
        if [ -n "$svc" ]; then
            printf '    %b端口 %s  /  %s%b\n' "$DIM" "${port:-未知}" "${ver:-未知}" "$RESET"
        fi
    fi
}

ui_snell_detail() {
    local major="$1" mode='' style="$DIM" raw=0
    if [ "$major" = 6 ]; then
        mode=$(snell_current_mode)
        case "$mode" in
            unsafe-raw) style="$RED"; mode='unsafe-raw 未加密'; raw=1 ;;
            '') mode='模式未知' ;;
        esac
    fi
    printf '    '
    if [ -n "$mode" ]; then
        printf '%b%s%b' "$style" "$mode" "$RESET"
        if [ "$raw" = 1 ] && [ "$UI_WIDE" = 0 ]; then
            printf '\n    '
        else
            printf '%b  /  %b' "$DIM" "$RESET"
        fi
    fi
    printf '%bShadowTLS %b' "$DIM" "$RESET"
    if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        ui_service_state shadowtls-snell
    else
        printf '%b未启用%b' "$DIM" "$RESET"
    fi
    printf '\n'
}

show_status() {
    local proto key name port ver major panel=0
    if [ "${1:-}" = panel ] || [ -t 1 ]; then
        panel=1
        ui_measure
        ui_panel_header
    else
        printf '\nPD-proxy  管理脚本 v%s\n' "$VERSION"
        echo '--------------------------------'
    fi
    for proto in $ALL_PROTOS; do
        key=$(pkey "$proto"); name=$(pname "$proto")
        if state_installed "$key"; then
            port=$(state_get "$key" port); ver=$(state_get "$key" version)
            if [ "$proto" = snell ]; then major=$(snell_installed_major 2>/dev/null || echo '?'); fi
            if [ "$panel" = 1 ]; then
                if [ "$proto" = snell ]; then name+=" v$major"; fi
                ui_panel_row "$name" "$(psvc "$proto")" "$port" "$ver"
            else
                printf '%s  %s\n' "$name" "$(ui_service_state "$(psvc "$proto")")"
                printf '  端口 %s | 服务端 %s\n' "${port:-未知}" "${ver:-未知}"
            fi
            if [ "$proto" = snell ]; then
                if [ "$panel" = 1 ]; then ui_snell_detail "$major"; continue; fi
                if [ "$major" = 6 ]; then snell_show_mode; fi
                if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
                    printf '  ShadowTLS: %s\n' "$(ui_service_state shadowtls-snell)"
                else
                    echo '  ShadowTLS: 未启用'
                fi
            fi
        elif [ "$panel" = 1 ]; then
            ui_panel_row "$name" '' '' ''
        else
            printf '%s  未安装\n' "$name"
        fi
    done
    if [ "$panel" = 1 ]; then
        if [ "$UI_WIDE" = 1 ]; then printf '\n'; fi
        printf '  %b代理可用性需用真实客户端验证%b\n' "$DIM" "$RESET"
        return 0
    fi
    echo '--------------------------------'
    printf '系统: %s\n' "${OS_PRETTY:-未知}"
    printf '可用内存: %s MB\n' "${MEM_AVAIL:-未知}"
    echo '运行状态不代表真实代理请求已验收'
    echo ''
}

show_config() {
    title "协议配置"
    echo -e "${CYAN}══════════════════════════════════════════${RESET}"
    local has_any=false proto key port credential rc=0
    for proto in $ALL_PROTOS; do
        key=$(pkey "$proto")
        if ! state_installed "$key"; then continue; fi
        has_any=true
        port=$(state_get "$key" "port")
        case "$proto" in
            snell) credential=$(conf_value "psk" "$(pdir snell)/snell.conf" || true) ;;
            hy2) credential=$(yaml_value "password" "$(pdir hy2)/config.yaml" || true) ;;
            vless) credential=$(json_value "id" "$(pdir vless)/config.json" || true) ;;
            anytls) credential=$(cat "$(pdir anytls)/.password" 2>/dev/null || true) ;;
            *) continue ;;
        esac
        if [ -z "$credential" ]; then
            warn "$(pname "$proto") 凭据缺失，已跳过配置输出"
            rc=1
        else
            "${proto}_output" "$port" "$credential" || rc=1
        fi
        echo ""
    done
    if ! $has_any; then
        echo -e "  ${YELLOW}暂无已安装的协议${RESET}"
        echo ""
    fi
    echo -e "${CYAN}══════════════════════════════════════════${RESET}"
    return "$rc"
}

# ============================================================
# BBR
# ============================================================

calculate_bbr_buf() {
    local mbps=${1:-1000} region=${2:-asia}
    [[ "$mbps" =~ ^[0-9]+$ ]] || mbps=1000
    local buf=""
    if [ "$region" = "overseas" ]; then
        [ "$mbps" -le 100 ] && buf=8
        [ "$mbps" -le 200 ] && [ -z "$buf" ] && buf=16
        [ "$mbps" -le 300 ] && [ -z "$buf" ] && buf=20
        [ "$mbps" -le 500 ] && [ -z "$buf" ] && buf=32
        [ "$mbps" -le 700 ] && [ -z "$buf" ] && buf=48
        [ -z "$buf" ] && buf=64
    else
        [ "$mbps" -le 100 ] && buf=6
        [ "$mbps" -le 200 ] && [ -z "$buf" ] && buf=8
        [ "$mbps" -le 300 ] && [ -z "$buf" ] && buf=10
        [ "$mbps" -le 500 ] && [ -z "$buf" ] && buf=12
        [ "$mbps" -le 700 ] && [ -z "$buf" ] && buf=14
        [ "$mbps" -le 1000 ] && [ -z "$buf" ] && buf=16
        [ "$mbps" -le 1500 ] && [ -z "$buf" ] && buf=20
        [ "$mbps" -le 2000 ] && [ -z "$buf" ] && buf=24
        [ "$mbps" -le 2500 ] && [ -z "$buf" ] && buf=28
        [ -z "$buf" ] && buf=32
    fi
    echo "$buf"
}

install_speedtest_cli() {
    local cpu_arch url tmpdir target="$SPEEDTEST_BIN" target_dir tmp_install="" backup=""
    local old_exists=0 expected actual digest tmp_start=${#_PD_TMPFILES[@]}
    target_dir=$(dirname "$target")
    [ -d "$target_dir" ] && [ ! -L "$target_dir" ] \
        || { err "speedtest 目标目录不安全: $target_dir"; return 1; }
    if [ -L "$target" ]; then
        err "拒绝覆盖 speedtest 符号链接: $target"
        return 1
    fi
    if [ -e "$target" ]; then
        [ -f "$target" ] || { err "speedtest 目标不是普通文件: $target"; return 1; }
        [ "$(state_get system speedtest_owned 2>/dev/null || true)" = 1 ] \
            || { err "发现不属于本脚本的 speedtest，拒绝覆盖: $target"; return 1; }
        expected=$(state_get system speedtest_sha256 2>/dev/null || true)
        expected=$(printf '%s' "$expected" | tr 'A-F' 'a-f')
        actual=$(sha256_file "$target" 2>/dev/null || true)
        [[ "$expected" =~ ^[0-9a-f]{64}$ ]] && [ "$actual" = "$expected" ] \
            || { err "speedtest 所有权摘要不匹配，拒绝覆盖: $target"; return 1; }
        old_exists=1
    elif command -v speedtest >/dev/null 2>&1; then
        return 0
    fi
    cpu_arch=$(uname -m)
    case "$cpu_arch" in
        x86_64|amd64) url="https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-linux-x86_64.tgz" ;;
        aarch64|arm64) url="https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-linux-aarch64.tgz" ;;
        *) warn "speedtest 不支持当前架构: $cpu_arch" >&2; return 1 ;;
    esac
    mktemp_dir_pd tmpdir
    download_https "$url" "$tmpdir/speedtest.tgz" "Ookla speedtest CLI 1.2.0" \
        || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    tar -tzf "$tmpdir/speedtest.tgz" | archive_paths_are_safe \
        || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    tar -xzf "$tmpdir/speedtest.tgz" -C "$tmpdir" >/dev/null 2>&1 \
        || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    [ -f "$tmpdir/speedtest" ] && [ ! -L "$tmpdir/speedtest" ] \
        || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    tmp_install=$(mktemp "$target_dir/.speedtest.XXXXXX") \
        || { cleanup_tmpfiles_from "$tmp_start"; return 1; }
    if ! install -m 0755 "$tmpdir/speedtest" "$tmp_install"; then
        rm -f "$tmp_install"; cleanup_tmpfiles_from "$tmp_start"; return 1
    fi
    if [ "$(id -u)" = 0 ] && ! chown root:root "$tmp_install"; then
        rm -f "$tmp_install"; cleanup_tmpfiles_from "$tmp_start"; return 1
    fi
    digest=$(sha256_file "$tmp_install") \
        || { rm -f "$tmp_install"; cleanup_tmpfiles_from "$tmp_start"; return 1; }
    if [ "$old_exists" = 1 ]; then
        backup=$(mktemp "$target_dir/.speedtest-backup.XXXXXX") \
            || { rm -f "$tmp_install"; cleanup_tmpfiles_from "$tmp_start"; return 1; }
        cp -p "$target" "$backup" \
            || { rm -f "$tmp_install" "$backup"; cleanup_tmpfiles_from "$tmp_start"; return 1; }
    fi
    # Recheck immediately before the rename so a resource created or changed
    # while the archive was prepared is never treated as ours.
    if [ "$old_exists" = 1 ]; then
        actual=$(sha256_file "$target" 2>/dev/null || true)
        if [ -L "$target" ] || [ ! -f "$target" ] || [ "$actual" != "$expected" ]; then
            err "speedtest 目标在安装期间发生变化，拒绝覆盖: $target"
            rm -f "$tmp_install" "$backup"
            cleanup_tmpfiles_from "$tmp_start"
            return 1
        fi
    elif [ -e "$target" ] || [ -L "$target" ]; then
        err "speedtest 目标在安装期间出现，拒绝覆盖: $target"
        rm -f "$tmp_install"
        cleanup_tmpfiles_from "$tmp_start"
        return 1
    fi
    if ! mv -f "$tmp_install" "$target"; then
        rm -f "$tmp_install" "$backup"; cleanup_tmpfiles_from "$tmp_start"; return 1
    fi
    if ! state_set_fields system "speedtest_owned=1" "speedtest_sha256=$digest"; then
        if [ "$old_exists" = 1 ]; then
            mv -f "$backup" "$target" || err "speedtest 状态写入失败且旧文件回滚失败: $target"
        else
            rm -f "$target"
        fi
        rm -f "$backup"
        cleanup_tmpfiles_from "$tmp_start"
        return 1
    fi
    rm -f "$backup"
    cleanup_tmpfiles_from "$tmp_start"
    return 0
}

parse_speedtest_upload() {
    sed -nE 's/.*[Uu]pload:[[:space:]]*([0-9]+)(\.[0-9]+)?.*/\1/p' | head -1
}

detect_bbr_bandwidth() {
    local choice="" server_id="" output="" upload="" servers="" attempt=0
    echo "" >&2
    echo -e "  ${MAGENTA}▸ 服务器带宽检测${RESET}" >&2
    echo "  [1] 自动检测（推荐）" >&2
    echo "  [2] 手动指定测速服务器 ID" >&2
    echo "  [3] 手动选择预设档位" >&2
    echo -ne "  ${MAGENTA}▸${RESET} 选择 [1]: " >&2
    read -r choice || choice=""
    choice=${choice:-1}
    case "$choice" in
        1)
            if ! install_speedtest_cli; then
                warn "speedtest 安装失败，使用默认 1000 Mbps" >&2
                echo 1000
                return 0
            fi
            step "正在搜索附近测速服务器..." >&2
            servers=$(speedtest --accept-license --accept-gdpr --servers 2>/dev/null | sed -nE 's/^[[:space:]]*([0-9]+).*/\1/p' | head -n 10 || true)
            [ -n "$servers" ] || servers="auto"
            for server_id in $servers; do
                attempt=$((attempt + 1))
                [ "$attempt" -gt 5 ] && break
                if [ "$server_id" = "auto" ]; then
                    output=$(speedtest --accept-license --accept-gdpr 2>&1 || true)
                else
                    output=$(speedtest --accept-license --accept-gdpr --server-id="$server_id" 2>&1 || true)
                fi
                upload=$(printf '%s\n' "$output" | parse_speedtest_upload || true)
                if [ -n "$upload" ] && ! printf '%s\n' "$output" | grep -qi 'FAILED\|error'; then
                    info "检测到上传带宽: ${upload} Mbps" >&2
                    echo "$upload"
                    return 0
                fi
            done
            warn "自动测速失败，使用默认 1000 Mbps" >&2
            echo 1000 ;;
        2)
            if ! install_speedtest_cli; then
                warn "speedtest 安装失败，使用默认 1000 Mbps" >&2
                echo 1000
                return 0
            fi
            echo -ne "  输入测速服务器 ID: " >&2
            read -r server_id || server_id=""
            if [[ "$server_id" =~ ^[0-9]+$ ]]; then
                output=$(speedtest --accept-license --accept-gdpr --server-id="$server_id" 2>&1 || true)
                upload=$(printf '%s\n' "$output" | parse_speedtest_upload || true)
                if [ -n "$upload" ] && ! printf '%s\n' "$output" | grep -qi 'FAILED\|error'; then
                    info "检测到上传带宽: ${upload} Mbps" >&2
                    echo "$upload"
                    return 0
                fi
            fi
            warn "指定服务器测速失败，使用默认 1000 Mbps" >&2
            echo 1000 ;;
        3)
            prompt_bbr_bandwidth_preset ;;
        *)
            echo 1000 ;;
    esac
}

prompt_bbr_bandwidth_preset() {
    local c custom
    echo "" >&2
    echo -e "  ${MAGENTA}▸ 手动选择带宽档位${RESET}" >&2
    echo "  [1] 100 Mbps   [2] 200 Mbps   [3] 300 Mbps" >&2
    echo "  [4] 500 Mbps   [5] 700 Mbps   [6] 1000 Mbps" >&2
    echo "  [7] 1500 Mbps  [8] 2000 Mbps  [9] 2500 Mbps" >&2
    echo "  [10] 自定义输入" >&2
    echo -ne "  ${MAGENTA}▸${RESET} 选择 [6]: " >&2
    read -r c || c=""
    case "${c:-6}" in
        1) echo 100 ;; 2) echo 200 ;; 3) echo 300 ;; 4) echo 500 ;; 5) echo 700 ;;
        6) echo 1000 ;; 7) echo 1500 ;; 8) echo 2000 ;; 9) echo 2500 ;;
        10)
            while true; do
                echo -ne "  输入带宽 Mbps: " >&2
                read -r custom || custom=""
                [[ "$custom" =~ ^[0-9]+$ ]] && [ "$custom" -gt 0 ] && { echo "$custom"; return 0; }
                warn "请输入有效数字" >&2
            done ;;
        *) echo 1000 ;;
    esac
}

prompt_bbr_region() {
    local c
    echo "" >&2
    echo -e "  ${MAGENTA}▸ 服务地区${RESET}" >&2
    echo "  [1] 亚太地区（港/日/新/韩等，RTT < 100ms）" >&2
    echo "  [2] 美国/欧洲（跨洋，RTT 150-300ms）" >&2
    echo -ne "  ${MAGENTA}▸${RESET} 选择 [1]: " >&2
    read -r c || c=""
    case "$c" in 2) echo overseas ;; *) echo asia ;; esac
}

apply_mss_clamp() {
    command -v iptables >/dev/null 2>&1 || return 0
    if iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -m comment --comment PD-proxy:mss -j TCPMSS --clamp-mss-to-pmtu >/dev/null 2>&1; then
        [ "$(state_get system mss_owned 2>/dev/null || true)" = 1 ] \
            || { err "发现带 PD-proxy 标记但所有权状态缺失的 MSS rule，拒绝接管"; return 1; }
        return 0
    fi
    iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -m comment --comment PD-proxy:mss -j TCPMSS --clamp-mss-to-pmtu \
        || { err "添加 MSS clamp 规则失败"; return 1; }
    state_set system mss_owned 1 || {
        iptables -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -m comment --comment PD-proxy:mss -j TCPMSS --clamp-mss-to-pmtu >/dev/null 2>&1 || true
        return 1
    }
}

write_bbr_persist_service() {
    if [ -e /usr/local/bin/pd-bbr-apply.sh ] \
        && { [ "$(state_get system bbr_persist_owned 2>/dev/null || true)" != 1 ] \
            || ! grep -q '^# PD-proxy owned resource$' /usr/local/bin/pd-bbr-apply.sh 2>/dev/null; }; then
        err "发现非本脚本所有的 /usr/local/bin/pd-bbr-apply.sh，拒绝覆盖"
        return 1
    fi
    if [ -e "$SYSTEMD_DIR/pd-bbr-apply.service" ] \
        && { [ "$(state_get system bbr_persist_owned 2>/dev/null || true)" != 1 ] \
            || ! unit_is_pd_owned "$SYSTEMD_DIR/pd-bbr-apply.service"; }; then
        err "发现非本脚本所有的 pd-bbr-apply.service，拒绝覆盖"
        return 1
    fi
    atomic_write_file /usr/local/bin/pd-bbr-apply.sh 755 <<'EOF' || return 1
#!/usr/bin/env bash
# PD-proxy owned resource
for d in /sys/class/net/*; do
    [ -e "$d" ] || continue
    dev=$(basename "$d")
    case "$dev" in lo|docker*|veth*|br-*|virbr*|zt*|tailscale*|wg*|tun*|tap*) continue ;; esac
    tc qdisc replace dev "$dev" root fq 2>/dev/null || true
done
EOF
    atomic_write_file "$SYSTEMD_DIR/pd-bbr-apply.service" 644 <<'EOF' || return 1
[Unit]
Description=PD-proxy: BBR network runtime tuning
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/pd-bbr-apply.sh

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload || return 1
    systemctl enable pd-bbr-apply.service >/dev/null || return 1
    state_set system bbr_persist_owned 1 || {
        systemctl disable --now pd-bbr-apply.service >/dev/null 2>&1 || true
        rm -f "$SYSTEMD_DIR/pd-bbr-apply.service" /usr/local/bin/pd-bbr-apply.sh
        systemctl daemon-reload >/dev/null 2>&1 || true
        return 1
    }
}

apply_tc_fq() {
    if ! command -v tc >/dev/null 2>&1; then return 0; fi
    local applied=0 dev
    for dev in $(ls /sys/class/net/ 2>/dev/null); do
        case "$dev" in
            lo|docker*|veth*|br-*|virbr*|zt*|tailscale*|wg*|tun*|tap*) continue ;;
        esac
        tc qdisc replace dev "$dev" root fq 2>/dev/null && applied=$((applied+1))
    done
    if [ "$applied" -gt 0 ]; then
        state_set system tc_fq_applied 1 || { err "记录 tc fq 运行时变更失败"; return 1; }
        info "已对 ${applied} 个网卡应用 fq 队列算法（即时生效）"
    fi
    return 0
}

select_xanmod_package() {
    if [ -n "${PD_XANMOD_PACKAGE:-}" ]; then
        echo "$PD_XANMOD_PACKAGE"
        return 0
    fi
    local flags=""
    flags=$(sed -n 's/^flags[[:space:]]*: //p' /proc/cpuinfo 2>/dev/null | head -1 || true)
    local has_v2=true has_v3=true f
    for f in cx16 lahf_lm popcnt sse4_1 sse4_2 ssse3; do
        echo " $flags " | grep -q " $f " || has_v2=false
    done
    for f in avx avx2 bmi1 bmi2 f16c fma movbe xsave; do
        echo " $flags " | grep -q " $f " || has_v3=false
    done
    if ! echo " $flags " | grep -Eq ' (lzcnt|abm) '; then
        has_v3=false
    fi
    if $has_v2 && $has_v3; then
        echo "linux-xanmod-x64v3"
    elif $has_v2; then
        echo "linux-xanmod-x64v2"
    else
        echo "linux-xanmod-x64v1"
    fi
}

select_xanmod_package_candidates() {
    local base_pkg
    base_pkg=$(select_xanmod_package)
    case "$base_pkg" in
        linux-xanmod-x64v1)
            printf '%s\n' linux-xanmod-x64v1 linux-xanmod-lts-x64v1 ;;
        linux-xanmod-x64v2)
            printf '%s\n' linux-xanmod-x64v2 linux-xanmod-lts-x64v2 ;;
        linux-xanmod-x64v3)
            printf '%s\n' linux-xanmod-x64v3 linux-xanmod-lts-x64v3 ;;
        *)
            printf '%s\n' "$base_pkg" ;;
    esac
}

xanmod_supported_codename() {
    case "$1" in
        bookworm|trixie|forky|sid|noble|plucky|questing|resolute|stonking|faye|gigi|wilma|xia|zara|zena) return 0 ;;
        *) return 1 ;;
    esac
}

check_xanmod_disk_space() {
    local root_avail boot_avail var_avail
    root_avail=$(df -Pm / 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
    [[ "$root_avail" =~ ^[0-9]+$ ]] || root_avail=0
    if [ "$root_avail" -lt 1200 ]; then
        warn "根分区可用空间不足：${root_avail}MB，安装 XanMod 内核建议至少 1200MB"
        warn "请先清理空间：apt-get clean && apt-get autoremove --purge"
        return 1
    fi
    if mountpoint -q /boot 2>/dev/null; then
        boot_avail=$(df -Pm /boot 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
        [[ "$boot_avail" =~ ^[0-9]+$ ]] || boot_avail=0
        if [ "$boot_avail" -lt 300 ]; then
            warn "/boot 可用空间不足：${boot_avail}MB，安装新内核建议至少 300MB"
            warn "请先清理旧内核或扩大 /boot 分区"
            return 1
        fi
    fi
    if mountpoint -q /var 2>/dev/null; then
        var_avail=$(df -Pm /var 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
        [[ "$var_avail" =~ ^[0-9]+$ ]] || var_avail=0
        if [ "$var_avail" -lt 600 ]; then
            warn "/var 可用空间不足：${var_avail}MB，APT 下载内核包建议至少 600MB"
            warn "请先清理 /var/cache/apt 或扩大 /var 分区"
            return 1
        fi
    fi
    return 0
}

ensure_xanmod_swap() {
    PD_XANMOD_SWAP_CREATED=0
    PD_XANMOD_SWAP_FSTAB_BAK=""
    local mem_total swap_total root_avail swap_mb=0 need_mb ans fstab_bak
    mem_total=$(free -m 2>/dev/null | awk '/^Mem:/{print $2}' || echo 0)
    swap_total=$(free -m 2>/dev/null | awk '/^Swap:/{print $2}' || echo 0)
    [[ "$mem_total" =~ ^[0-9]+$ ]] || mem_total=0
    [[ "$swap_total" =~ ^[0-9]+$ ]] || swap_total=0
    [ "$mem_total" -gt 0 ] || return 0
    [ "$mem_total" -ge 1024 ] || swap_mb=1024
    [ "$mem_total" -lt 512 ] && swap_mb=1536
    [ "$swap_total" -ge 512 ] && return 0
    [ "$swap_mb" -gt 0 ] || return 0
    if [ -e /swapfile ] || [ -L /swapfile ]; then
        warn "检测到 /swapfile 已存在，避免覆盖现有路径，已停止 BBRv3 安装"
        return 1
    fi
    root_avail=$(df -Pm / 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
    [[ "$root_avail" =~ ^[0-9]+$ ]] || root_avail=0
    need_mb=$((swap_mb + 1500))
    if [ "$root_avail" -lt "$need_mb" ]; then
        warn "内存 ${mem_total}MB 且 swap 不足，但根分区可用 ${root_avail}MB，不足以安全创建 ${swap_mb}MB swap 并安装内核"
        warn "请扩容磁盘或手动清理后重试；已停止 BBRv3 安装"
        return 1
    fi
    warn "检测到内存较小：${mem_total}MB，当前 swap：${swap_total}MB"
    warn "建议创建 ${swap_mb}MB swap，降低内核安装时内存不足风险"
    echo -ne "  是否创建 swap？(y/N): "
    read -r ans || ans=""
    [ "$ans" = "y" ] || [ "$ans" = "Y" ] || { info "已跳过 swap 创建"; return 0; }
    step "创建 ${swap_mb}MB swap..."
    fstab_bak="/etc/fstab.pdproxy.$(date +%Y%m%d%H%M%S).bak"
    cp /etc/fstab "$fstab_bak" 2>/dev/null || true
    if command -v fallocate >/dev/null 2>&1 && fallocate -l "${swap_mb}M" /swapfile 2>/dev/null; then
        :
    elif ! dd if=/dev/zero of=/swapfile bs=1M count="$swap_mb" status=none 2>/dev/null; then
        rm -f /swapfile
        [ -f "$fstab_bak" ] && cp "$fstab_bak" /etc/fstab 2>/dev/null || true
        warn "swap 文件创建失败，已停止 BBRv3 安装"
        return 1
    fi
    chmod 600 /swapfile
    if ! mkswap /swapfile >/dev/null 2>&1 || ! swapon /swapfile >/dev/null 2>&1; then
        swapoff /swapfile >/dev/null 2>&1 || true
        rm -f /swapfile
        [ -f "$fstab_bak" ] && cp "$fstab_bak" /etc/fstab 2>/dev/null || true
        warn "swap 创建失败，已回滚，已停止 BBRv3 安装"
        return 1
    fi
    if ! grep -q '^/swapfile ' /etc/fstab 2>/dev/null; then
        local fstab_tmp
        fstab_tmp=$(mktemp /etc/.fstab.pd.XXXXXX) || return 1
        if ! awk '{ print } END { print "/swapfile none swap sw 0 0" }' /etc/fstab > "$fstab_tmp" \
            || ! atomic_write_file /etc/fstab 644 < "$fstab_tmp"; then
            rm -f "$fstab_tmp"
            swapoff /swapfile >/dev/null 2>&1 || true
            rm -f /swapfile
            [ -f "$fstab_bak" ] && cp "$fstab_bak" /etc/fstab 2>/dev/null || true
            warn "写入 /etc/fstab 失败，swap 已回滚，已停止 BBRv3 安装"
            return 1
        fi
        rm -f "$fstab_tmp"
    fi
    PD_XANMOD_SWAP_CREATED=1
    PD_XANMOD_SWAP_FSTAB_BAK="$fstab_bak"
    state_set system swap_owned 1 || { rollback_xanmod_swap_if_created; return 1; }
    state_set system swap_bytes "$(stat -c%s /swapfile 2>/dev/null || echo 0)" || { rollback_xanmod_swap_if_created; return 1; }
    state_set system swap_fstab_owned 1 || { rollback_xanmod_swap_if_created; return 1; }
    info "swap 已创建并启用：${swap_mb}MB"
}

rollback_xanmod_swap_if_created() {
    [ "${PD_XANMOD_SWAP_CREATED:-0}" = "1" ] || return 0
    swapoff /swapfile >/dev/null 2>&1 || true
    rm -f /swapfile
    if [ -n "${PD_XANMOD_SWAP_FSTAB_BAK:-}" ] && [ -f "$PD_XANMOD_SWAP_FSTAB_BAK" ]; then
        cp "$PD_XANMOD_SWAP_FSTAB_BAK" /etc/fstab 2>/dev/null || true
    else
        sed -i '\#^/swapfile #d' /etc/fstab 2>/dev/null || true
    fi
    PD_XANMOD_SWAP_CREATED=0
    state_set system swap_owned 0 2>/dev/null || true
    state_set system swap_fstab_owned 0 2>/dev/null || true
    warn "已回滚本次为 BBRv3 创建的 swap"
}

recover_xanmod_apt_failure() {
    rm -f /etc/apt/sources.list.d/xanmod-release.list
    apt-get -f install -y >/dev/null 2>&1 || true
    apt-get clean >/dev/null 2>&1 || true
}

enable_bbr() {
    local running_cc buf_mb buf_bytes band region
    running_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "")

    # ① 已运行：输出摘要，但仍继续刷新调优参数
    if [ "$running_cc" = "bbr" ]; then
        local qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "?")
        local rmem_max=$(sysctl -n net.core.rmem_max 2>/dev/null || echo "?")
        echo -e "  BBR 已运行：${GREEN}${running_cc}${RESET} / qdisc: ${CYAN}${qdisc}${RESET}"
        echo -e "  缓冲上限: rmem_max=$(numfmt --to=iec "$rmem_max" 2>/dev/null || echo "$rmem_max")"
    fi

    # ② 未运行 BBR 时才检查内核/虚拟化；已运行 BBR 则允许刷新调优参数。
    if [ "$running_cc" != "bbr" ]; then
        local kernel_major kernel_minor
        kernel_major=$(uname -r | cut -d. -f1)
        kernel_minor=$(uname -r | cut -d. -f2 | sed 's/[^0-9].*//')
        [[ "$kernel_major" =~ ^[0-9]+$ ]] || kernel_major=0
        [[ "$kernel_minor" =~ ^[0-9]+$ ]] || kernel_minor=0
        if [ "$kernel_major" -lt 4 ] || { [ "$kernel_major" -eq 4 ] && [ "$kernel_minor" -lt 9 ]; }; then
            warn "内核版本过低 ($(uname -r))，BBR 需要 ≥ 4.9"
            return 1
        fi

        if detect_virt 2>/dev/null | grep -qiE 'openvz|virtuozzo|lxc'; then
            warn "当前虚拟化环境不支持加载内核模块，无法开启 BBR"
            return 1
        fi
    fi

    # 不改写 /etc/sysctl.conf 或用户的其他 sysctl 文件，只管理自己的独立文件。

    # ⑤ 按 vps-tcp-tune 逻辑：自动/手动带宽 + 地区决定缓冲区
    if [ -n "${PD_BBR_BANDWIDTH:-}" ]; then
        band="$PD_BBR_BANDWIDTH"
    elif [ -t 0 ]; then
        band=$(detect_bbr_bandwidth)
    else
        band=1000
    fi
    if [ -n "${PD_BBR_REGION:-}" ]; then
        region="$PD_BBR_REGION"
    elif [ -t 0 ]; then
        region=$(prompt_bbr_region)
    else
        region=asia
    fi
    [[ "$band" =~ ^[0-9]+$ ]] || band=1000
    case "$region" in asia|overseas) ;; *) region=asia ;; esac
    buf_mb=$(calculate_bbr_buf "$band" "$region")
    buf_bytes=$((buf_mb * 1024 * 1024))

    local region_label="亚太"
    [ "$region" = "overseas" ] && region_label="欧美"

    step "开启 BBR (带宽: ${band} Mbps / 地区: ${region_label} / 缓冲: ${buf_mb} MB)"

    # ⑥ 写入独立配置文件
    mkdir -p /etc/sysctl.d
    local sysctl_conf=/etc/sysctl.d/99-pdproxy.conf
    if [ -e "$sysctl_conf" ] \
        && { [ "$(state_get system bbr_sysctl_owned 2>/dev/null || true)" != 1 ] \
            || ! grep -q '^# PD-proxy owned resource$' "$sysctl_conf" 2>/dev/null; }; then
        err "$sysctl_conf 已存在且所有权未知，拒绝覆盖"
        return 1
    fi
    atomic_write_file "$sysctl_conf" 644 << SYSCTL_EOF || return 1
# PD-proxy owned resource
# BBR 优化 ($(date '+%F %T'))
# 带宽: ${band} Mbps | 地区: ${region_label} | 缓冲: ${buf_mb} MB

# 拥塞控制
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr

# TCP 缓冲 (${buf_mb}MB)
net.core.rmem_max=${buf_bytes}
net.core.wmem_max=${buf_bytes}
net.ipv4.tcp_rmem=4096 87380 ${buf_bytes}
net.ipv4.tcp_wmem=4096 65536 ${buf_bytes}

# 连接优化
net.ipv4.tcp_tw_reuse=1
net.ipv4.ip_local_port_range=1024 65535
net.core.somaxconn=4096
net.ipv4.tcp_max_syn_backlog=8192
net.core.netdev_max_backlog=5000

# TCP 高级
net.ipv4.tcp_slow_start_after_idle=0
net.ipv4.tcp_mtu_probing=1
net.ipv4.tcp_notsent_lowat=16384
net.ipv4.tcp_fastopen=3

# 连接回收
net.ipv4.tcp_fin_timeout=15
net.ipv4.tcp_max_tw_buckets=5000

# 保活
net.ipv4.tcp_keepalive_time=300
net.ipv4.tcp_keepalive_intvl=30
net.ipv4.tcp_keepalive_probes=5

# UDP (Hysteria2 / QUIC)
net.ipv4.udp_rmem_min=8192
net.ipv4.udp_wmem_min=8192

# 安全
net.ipv4.tcp_syncookies=1

# 虚拟内存与调度优化
vm.swappiness=5
vm.dirty_ratio=15
vm.dirty_background_ratio=5
vm.overcommit_memory=1
vm.vfs_cache_pressure=50
kernel.sched_autogroup_enabled=0
SYSCTL_EOF
    state_set system bbr_sysctl_owned 1 || { rm -f "$sysctl_conf"; return 1; }

    # ⑦ 应用：先尝试加载模块，再应用 sysctl，避免 congestion_control=bbr 失败提前退出。
    modprobe tcp_bbr 2>/dev/null || true
    sysctl -p "$sysctl_conf" >/dev/null 2>&1 || { err "部分 BBR 内核参数应用失败"; return 1; }

    # ⑧ tc fq 即时生效
    apply_tc_fq || return 1
    apply_mss_clamp || return 1
    write_bbr_persist_service || return 1

    # ⑨ 验证
    running_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "")
    if [ "$running_cc" = "bbr" ]; then
        info "BBR 已开启 (${running_cc})"
    else
        warn "BBR 未生效 (当前: ${running_cc})，可能需要重启系统"
        return 1
    fi
    return 0
}

# ---- BBRv3 内核（XanMod）----
enable_bbrv3_kernel() {
    info "正在检查内核..."

    # ① 已安装
    if grep -qi 'xanmod' /proc/version 2>/dev/null; then
        info "XanMod 内核已运行，将检查仓库中是否有可更新内核"
    fi

    # ② 虚拟化限制
    if detect_virt 2>/dev/null | grep -qiE 'openvz|virtuozzo|lxc'; then
        warn "当前虚拟化环境不支持更换内核（$(detect_virt 2>/dev/null)），跳过"
        return 1
    fi

    # ③ 架构限制：XanMod x64 系列仅适用于 x86_64/amd64
    case "$(uname -m)" in
        x86_64|amd64) ;;
        *) warn "XanMod x64 内核仅支持 x86_64/amd64，当前架构: $(uname -m)"; return 1 ;;
    esac

    # ④ 确认
    echo ""
    warn "安装 XanMod 内核后需要重启系统才能生效"
    echo -ne "  是否继续？(y/N): "
    read -r ans || ans=""
    [ "$ans" != "y" ] && [ "$ans" != "Y" ] && { info "已取消"; return 0; }

    # ⑤ 安装依赖
    step "安装 XanMod BBRv3 内核..."
    check_xanmod_disk_space || return 1
    ensure_xanmod_swap || return 1
    apt-get update -qq || { rollback_xanmod_swap_if_created; warn "apt-get update 失败，无法安装 XanMod"; return 1; }
    apt-get install -y -qq gnupg lsb-release curl ca-certificates >/dev/null || { rollback_xanmod_swap_if_created; warn "安装 XanMod 依赖失败"; return 1; }
    mkdir -p /etc/apt/keyrings || return 1

    local key_tmp
    mktemp_pd key_tmp
    curl_https -fsSL https://dl.xanmod.org/archive.key -o "$key_tmp" || { rollback_xanmod_swap_if_created; warn "下载 XanMod GPG key 失败"; return 1; }
    if [ -n "${PD_XANMOD_KEY_SHA256:-}" ]; then
        verify_expected_sha256 "$key_tmp" "$PD_XANMOD_KEY_SHA256" "XanMod archive.key" \
            || { rollback_xanmod_swap_if_created; return 1; }
    elif [ "${PD_STRICT_CHECKSUM:-0}" = 1 ]; then
        rollback_xanmod_swap_if_created
        err "XanMod archive.key 未设置 PD_XANMOD_KEY_SHA256；严格模式拒绝导入"
        return 1
    else
        warn "XanMod archive.key 仅由 HTTPS 获取，未固定独立摘要；可设置 PD_XANMOD_KEY_SHA256"
    fi
    if [ -e /etc/apt/keyrings/xanmod-archive-keyring.gpg ]; then
        local old_key_sha current_key_sha
        old_key_sha=$(state_get system xanmod_key_sha256 2>/dev/null || true)
        current_key_sha=$(sha256_file /etc/apt/keyrings/xanmod-archive-keyring.gpg 2>/dev/null || true)
        if [ "$(state_get system xanmod_key_owned 2>/dev/null || true)" != 1 ] \
            || [ -z "$old_key_sha" ] || [ "$old_key_sha" != "$current_key_sha" ]; then
            warn "XanMod keyring 已存在但所有权/摘要无法确认，拒绝覆盖"
            rollback_xanmod_swap_if_created
            return 1
        fi
    fi
    rm -f /etc/apt/keyrings/xanmod-archive-keyring.gpg || return 1
    gpg --dearmor -o /etc/apt/keyrings/xanmod-archive-keyring.gpg "$key_tmp" 2>/dev/null || { rollback_xanmod_swap_if_created; warn "导入 XanMod GPG key 失败"; return 1; }
    state_set system xanmod_key_owned 1 || { rm -f /etc/apt/keyrings/xanmod-archive-keyring.gpg; return 1; }
    state_set system xanmod_key_sha256 "$(sha256_file /etc/apt/keyrings/xanmod-archive-keyring.gpg)" \
        || { rm -f /etc/apt/keyrings/xanmod-archive-keyring.gpg; return 1; }
    local codename
    codename=$(lsb_release -sc 2>/dev/null || sed -n 's/^VERSION_CODENAME=//p' /etc/os-release 2>/dev/null | head -1 || true)
    [ -n "$codename" ] || { rollback_xanmod_swap_if_created; warn "无法识别系统代号，无法添加 XanMod 源"; return 1; }
    if ! xanmod_supported_codename "$codename"; then
        warn "XanMod 官方源暂不支持当前系统代号: $codename"
        warn "支持: bookworm/trixie/forky/sid/noble/plucky/questing/resolute/stonking 以及 Linux Mint faye/gigi/wilma/xia/zara/zena"
        warn "已取消 BBRv3 内核安装；可继续使用 pd --bbr 开启普通 BBR"
        rollback_xanmod_swap_if_created
        return 1
    fi
    if [ -e /etc/apt/sources.list.d/xanmod-release.list ] \
        && { [ "$(state_get system xanmod_repo_owned 2>/dev/null || true)" != 1 ] \
            || ! grep -q '^# PD-proxy owned resource$' /etc/apt/sources.list.d/xanmod-release.list 2>/dev/null; }; then
            warn "XanMod 源已存在且所有权未知，拒绝覆盖"
            rollback_xanmod_swap_if_created
            return 1
    fi
    printf '%s\n' "# PD-proxy owned resource" "deb [signed-by=/etc/apt/keyrings/xanmod-archive-keyring.gpg] https://deb.xanmod.org ${codename} main" \
        | atomic_write_file /etc/apt/sources.list.d/xanmod-release.list 644 || return 1
    state_set system xanmod_repo_owned 1 || { rm -f /etc/apt/sources.list.d/xanmod-release.list; return 1; }
    state_set system xanmod_key_owned 1 || return 1

    apt-get update -qq || { rm -f /etc/apt/sources.list.d/xanmod-release.list; rollback_xanmod_swap_if_created; warn "刷新 XanMod APT 源失败，已移除 XanMod 源"; return 1; }
    local xanmod_pkg="" candidate
    while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        if apt-cache show "$candidate" >/dev/null 2>&1; then
            xanmod_pkg="$candidate"
            break
        fi
        warn "当前系统源中没有 $candidate 包，尝试下一个兼容包..."
    done < <(select_xanmod_package_candidates)
    if [ -z "$xanmod_pkg" ]; then
        rm -f /etc/apt/sources.list.d/xanmod-release.list
        warn "当前 XanMod 源没有适合此 CPU/系统的内核包，已移除 XanMod 源"
        rollback_xanmod_swap_if_created
        return 1
    fi
    info "选择内核包: $xanmod_pkg"
    if ! apt-get install -y -qq "$xanmod_pkg" 2>/dev/null; then
        recover_xanmod_apt_failure
        rollback_xanmod_swap_if_created
        warn "XanMod 内核安装失败，已移除 XanMod 源并尝试修复 APT 状态"
        warn "如果日志出现 No space left on device，请清理磁盘后重试：apt-get clean && apt-get autoremove --purge"
        return 1
    fi
    update-grub 2>/dev/null || true

    info "XanMod BBRv3 内核已安装"
    echo ""
    warn "需要重启才能生效，重启后执行 pd --bbr 即可开启 BBRv3"
    echo -ne "  是否现在重启？(y/N): "
    read -r ans || ans=""
    [ "$ans" != "y" ] && [ "$ans" != "Y" ] && { info "请稍后手动重启"; return 0; }
    reboot
}

# ============================================================
# 自安装（pd 命令）
# ============================================================

fetch_self_update() {
    local dest="$1"
    validate_https_url "$SCRIPT_URL" 2>/dev/null || { err "管理脚本下载地址必须使用 HTTPS"; return 1; }
    if [ "$SCRIPT_URL" != "$DEFAULT_SCRIPT_URL" ] && [ -z "${PD_SCRIPT_SHA256:-}" ]; then
        err "自定义 PD_SCRIPT_URL 必须同时设置 PD_SCRIPT_SHA256，拒绝静默信任"
        return 1
    fi
    curl_https -fsSL --retry 3 --connect-timeout 15 --max-time 120 "$SCRIPT_URL" -o "$dest" 2>/dev/null \
        || { err "管理脚本下载失败，请检查网络和下载源"; return 1; }
    if [ -n "${PD_SCRIPT_SHA256:-}" ]; then
        verify_expected_sha256 "$dest" "$PD_SCRIPT_SHA256" "PD-proxy 自更新脚本" || return 1
    elif [ "${PD_STRICT_CHECKSUM:-0}" = 1 ]; then
        err "自更新脚本没有 PD_SCRIPT_SHA256；严格模式拒绝继续"
        return 1
    fi
}

download_manager_candidate() {
    local file="$1" version
    fetch_self_update "$file" || return 1
    [ -s "$file" ] || { err "下载的管理脚本为空"; return 1; }
    version=$(script_file_version "$file") || { err "管理脚本版本声明缺失、重复或格式无效"; return 1; }
    bash -n "$file" 2>/dev/null || { err "管理脚本语法校验失败"; return 1; }
    # 空脚本和在完整函数处被截断的脚本也可以通过 bash -n。
    awk '
        NR == 1 && /^#!\/(usr\/bin\/env |bin\/)bash$/ { shell=1 }
        /^# PD-proxy / { project=1 }
        /^self_install\(\) *\{/ { installer=1 }
        /^cli_dispatch\(\) *\{/ { cli=1 }
        NF { last=$0 }
        END { exit !(shell && project && installer && cli && last == "menu_main") }
    ' "$file" || { err "下载内容缺少 PD-proxy 入口或脚本不完整"; return 1; }
    printf '%s\n' "$version"
}

manager_latest_version() (
    local tmp_pd
    mktemp_pd tmp_pd
    trap 'rm -f -- "$tmp_pd"' EXIT
    download_manager_candidate "$tmp_pd"
)

atomic_install_script() {
    local source="$1" target="$BASE_DIR/install.sh" tmp
    [ ! -L "$target" ] || { err "拒绝覆盖符号链接脚本: $target"; return 1; }
    [ ! -e "$target" ] || [ -f "$target" ] || { err "管理脚本目标不是普通文件"; return 1; }
    tmp=$(mktemp "$BASE_DIR/.install.sh.XXXXXX") || return 1
    cp "$source" "$tmp" || { rm -f "$tmp"; return 1; }
    chmod 755 "$tmp" || { rm -f "$tmp"; return 1; }
    [ "$(id -u)" != 0 ] || chown root:root "$tmp" || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$target" || { rm -f "$tmp"; return 1; }
}

self_install() {
    local source_path="${BASH_SOURCE[0]}" target="$BASE_DIR/install.sh" tmp_pd
    local installed_ver="" candidate_ver="$VERSION" order="" downloaded=false
    assert_base_dir_safe || return 1
    if [ -L "$INSTALLED_BIN" ]; then
        [ "$(readlink "$INSTALLED_BIN")" = "$target" ] \
            || { err "pd 入口指向未知目标，拒绝覆盖: $INSTALLED_BIN"; return 1; }
    elif [ -e "$INSTALLED_BIN" ]; then
        err "pd 入口已存在且非本脚本符号链接，拒绝覆盖: $INSTALLED_BIN"
        return 1
    fi
    [ ! -L "$target" ] || { err "拒绝覆盖符号链接脚本: $target"; return 1; }
    [ ! -e "$target" ] || [ -f "$target" ] || { err "管理脚本目标不是普通文件"; return 1; }
    if [ -f "$target" ]; then
        # 以锁内实际版本为准，避免旧菜单会话覆盖刚刚完成的更新。
        installed_ver=$(script_file_version "$target") || { err "无法确认已安装管理脚本版本，拒绝覆盖"; return 1; }
    fi

    case "$source_path" in
        ""|bash|-|pd|/dev/fd/*|/proc/*/fd/*) source_path="" ;;
    esac
    if [ "${PD_UPDATE:-0}" = 1 ] || [ ! -f "$source_path" ]; then
        mktemp_pd tmp_pd
        candidate_ver=$(download_manager_candidate "$tmp_pd") || return 1
        if [ -n "${PD_EXPECTED_MANAGER_VERSION:-}" ] && [ "$candidate_ver" != "$PD_EXPECTED_MANAGER_VERSION" ]; then
            err "管理脚本目标版本已变化，请重新检查更新并确认"
            return 1
        fi
        source_path="$tmp_pd"
        downloaded=true
    fi
    order=$(update_version_order "${installed_ver:-$VERSION}" "$candidate_ver") || return 1
    if [ "$order" = older ]; then
        err "管理脚本 v$candidate_ver 低于当前 v${installed_ver:-$VERSION}，拒绝降级"
        return 1
    fi
    if [ -n "$installed_ver" ] && [ "$order" = same ] && [ -L "$INSTALLED_BIN" ] && [ -x "$target" ]; then
        if [ "${PD_UPDATE:-0}" = 1 ]; then info "PD 管理脚本已是 v${installed_ver}，跳过更新"; fi
        return 0
    fi

    mkdir -p "$BASE_DIR" || return 1
    chmod 755 "$BASE_DIR" || return 1
    [ "$(id -u)" != 0 ] || chown root:root "$BASE_DIR" || return 1
    printf '%s\n' "PD-proxy owned resource" | atomic_write_file "$BASE_DIR/.pd-proxy-owned" 600 || return 1
    if [ -z "$installed_ver" ] || [ "$order" = newer ]; then
        if $downloaded && [ -z "${PD_SCRIPT_SHA256:-}" ]; then
            warn "官方管理脚本已通过 HTTPS、结构和语法校验，可设置 PD_SCRIPT_SHA256 固定内容"
        fi
        atomic_install_script "$source_path" || return 1
    else
        chmod 755 "$target" || return 1
        [ "$(id -u)" != 0 ] || chown root:root "$target" || return 1
    fi
    [ -L "$INSTALLED_BIN" ] || ln -s "$target" "$INSTALLED_BIN" || return 1
    if [ "${PD_UPDATE:-0}" = 1 ]; then
        if [ -n "$installed_ver" ] && [ "$order" = newer ]; then
            record_update manager "$installed_ver" "$candidate_ver"
        fi
        info "PD 管理脚本当前版本 v$candidate_ver"
    fi
}

# ============================================================
# IPv4 / IPv6 端口转发。旧规则的七列不变，第八列指定域名解析族。
# ============================================================

forward_dir()        { printf '%s/forward' "$BASE_DIR"; }
forward_rules_file() { printf '%s/rules' "$(forward_dir)"; }
forward_apply_file() { printf '%s/apply.sh' "$(forward_dir)"; }
forward_unit_file()  { printf '%s/pd-port-forward.service' "$SYSTEMD_DIR"; }
forward_sysctl_file(){ printf '%s' /etc/sysctl.d/99-pd-port-forward.conf; }

forward_validate_ipv4() {
    valid_ipv4 "$1" || return 1
    [[ "$1" != 0.* && "$1" != 127.* && "$1" != 169.254.* && ! "$1" =~ (^|\.)0[0-9] && "${1%%.*}" -lt 224 ]] || return 1
}

forward_validate_ipv6() {
    # 仅全局单播和 ULA；拒绝回环、链路本地、组播和 IPv4 映射地址。
    valid_ipv6 "$1" && [[ "$1" =~ ^([23][0-9a-fA-F]{3}|[fF][cCdD][0-9a-fA-F]{2}): ]]
}

forward_is_domain() {
    local host="$1" label
    local -a labels
    [[ "${#host}" -le 253 && "$host" == *.* && "$host" != .* && "$host" != *. &&
        "$host" != *..* && "$host" =~ ^[A-Za-z0-9.-]+$ && "${host##*.}" =~ [A-Za-z] ]] || return 1
    IFS=. read -r -a labels <<< "$host"
    for label in "${labels[@]}"; do
        [[ "${#label}" -le 63 && "$label" != -* && "$label" != *- ]] || return 1
    done
}

forward_validate_host() {
    forward_validate_ipv4 "$1" || forward_validate_ipv6 "$1" || forward_is_domain "$1" ||
        { err "请输入有效 IPv4、IPv6（不带方括号）或完整域名"; return 1; }
}

forward_ports() {
    local spec="$1" first="${1%-*}" last="${1##*-}"
    [[ "$spec" =~ ^[1-9][0-9]{0,4}(-[1-9][0-9]{0,4})?$ ]] &&
        { [ "$spec" = "$first" ] || [ "$first" -lt "$last" ]; } && [ "$last" -le 65535 ] ||
        { err "端口应为 1–65535 或连续范围，例如 20000-20100"; return 1; }
}

forward_port_pair() {
    forward_ports "$1" && forward_ports "$2" || return 1
    local width=$((${1##*-} - ${1%-*})) dest=$((${2##*-} - ${2%-*}))
    [ "$dest" = 0 ] || [ "$width" = "$dest" ] ||
        { err "目标须为单端口或与入口等长的端口段"; return 1; }
}

forward_validate_name() {
    [[ -n "$1" && "${#1}" -le 40 && "$1" != *'|'* && ! "$1" =~ [[:cntrl:]] ]] ||
        { err "名称须为 1–40 个字符，不能包含竖线或控制字符"; return 1; }
}

forward_validate_proto() {
    case "$1" in tcp|udp|both) return 0 ;; *) err "转发协议必须是 tcp、udp 或 both"; return 1 ;; esac
}

forward_validate_id() {
    [[ "$1" =~ ^pf[0-9]{4}$ ]] || { err "转发编号无效"; return 1; }
}

forward_validate_family() {
    case "$2" in
        4) forward_validate_ipv4 "$1" || forward_is_domain "$1" ;;
        6) forward_validate_ipv6 "$1" || forward_is_domain "$1" ;;
        dual) forward_is_domain "$1" ;;
        *) return 1 ;;
    esac
}

# 只允许显式 IP 使用私网地址。域名变化不得把公网入口指向内网或本机。
forward_dns_safe() {
    if [ "$1" = 6 ]; then
        forward_validate_ipv6 "$2" && [[ "$2" = [23]* ]]
    else
        forward_validate_ipv4 "$2" || return 1
        case "$2" in 10.*|169.254.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 1 ;; esac
    fi
}

forward_resolve() {
    local host="$1" family="$2" previous="${3:-}" answers ip rest first=""
    answers=$(timeout 6 getent "ahostsv$family" "$host") || return 1
    while read -r ip rest; do
        forward_dns_safe "$family" "$ip" || continue
        [ -n "$first" ] || first="$ip"
        if [ "$ip" = "$previous" ]; then first="$ip"; break; fi
    done <<< "$answers"
    [ -n "$first" ] || return 1
    printf '%s\n' "$first"
}

# 与 nft 的 IPv6 输出统一为小写、最长连续零段压缩格式。
forward_compact6() {
    awk -v ip="$1" 'BEGIN {
        n=split(tolower(ip),s,"::")
        l=split(s[1],a,":"); r=split(s[2],b,":")
        for(i=1;i<=8;i++) {
            x=(i<=l?a[i]:(i>8-r?b[i-8+r]:"0"))
            sub(/^0+/,"",x); v[i]=(x==""?"0":x)
            run=(v[i]=="0"?run+1:0)
            if(run>1 && run>best){best=run; start=i-run+1}
        }
        for(i=1;i<=8;i++){
            if(i==start){out=out "::"; i+=best-1; continue}
            out=out (i>1 && substr(out,length(out),1)!=":"?":":"") v[i]
        }
        print out
    }'
}

forward_route_check() {
    local route
    route=$(ip "-$1" route get "$2" 2>/dev/null) || { err "目标 IPv$1 无路由"; return 1; }
    case "$route" in ''|local\ *|broadcast\ *|unreachable\ *|*" dev lo "*) err "拒绝指向本机或不可达的转发目标"; return 1 ;; esac
}

# active 保存上次成功的解析结果。域名解析和 nft 预检完成前不改运行态。
forward_compile() {
    local rules="$1" old="$2" mode="$3" id enabled proto listen host dest name family af addr last transport
    while IFS='|' read -r id enabled proto listen host dest name family; do
        [ "$enabled" = 1 ] || continue
        family="${family:-4}"
        for af in 4 6; do
            [ "$family" = dual ] || [ "$family" = "$af" ] || continue
            addr="$host"
            if forward_is_domain "$host"; then
                last=""
                if [ -f "$old" ]; then
                    last=$(awk -F'|' -v key="$id" -v af="$af" -v host="$host" '$1==key && $2==af && $7==host {print $5; exit}' "$old") || return 1
                fi
                if [ "$mode" = restore ] || { [ "$mode" = edit ] && [ -n "$last" ]; }; then
                    addr="$last"
                else
                    addr=$(forward_resolve "$host" "$af" "$last") ||
                        { err "$id 域名 IPv$af 解析失败，保留原规则"; return 1; }
                fi
                forward_dns_safe "$af" "$addr" || { err "$id 无有效的 IPv$af 缓存"; return 1; }
            fi
            if [ "$af" = 6 ]; then addr=$(forward_compact6 "$addr") || return 1; fi
            if [ "$mode" != restore ]; then forward_route_check "$af" "$addr" || return 1; fi
            for transport in tcp udp; do
                [ "$proto" = both ] || [ "$proto" = "$transport" ] || continue
                printf '%s|%s|%s|%s|%s|%s|%s\n' "$id" "$af" "$transport" "$listen" "$addr" "$dest" "$host" || return 1
            done
        done
    done < "$rules"
}

forward_prepare_dir() {
    local dir rules
    dir=$(forward_dir); rules=$(forward_rules_file)
    state_path_prepare || return 1
    [ ! -L "$dir" ] || { err "拒绝使用符号链接转发目录: $dir"; return 1; }
    if [ -e "$dir" ] && [ ! -f "$dir/.pd-proxy-owned" ]; then
        err "端口转发目录缺少 PD-proxy 所有权标记: $dir"
        return 1
    fi
    mkdir -p "$dir" || return 1
    chmod 700 "$dir" || return 1
    if [ ! -f "$dir/.pd-proxy-owned" ]; then
        printf '%s\n' 'PD-proxy owned resource' | atomic_write_file "$dir/.pd-proxy-owned" 600 || return 1
    fi
    [ ! -L "$rules" ] || { err "拒绝使用符号链接转发状态文件"; return 1; }
    [ ! -e "$rules" ] || [ -f "$rules" ] || { err "转发状态路径不是普通文件"; return 1; }
    if [ ! -f "$rules" ]; then
        : | atomic_write_file "$rules" 600 || return 1
    fi
}

# CLI、开机脚本和删除路径共用所有权检查。两个地址族均通过后才能写入。
forward_runtime_guard() {
    local dir="$1" tables listing line rules af family tool owned=0 has jump chain
    _PF_NFT4=""; _PF_NFT6=""; _PF_XT4=""; _PF_XT6=""
    if [ -e "$dir" ] || [ -L "$dir" ]; then
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ ! -L "$dir/.pd-proxy-owned" ] &&
            [ -f "$dir/.pd-proxy-owned" ] && grep -Fxq 'PD-proxy owned resource' "$dir/.pd-proxy-owned" || return 1
        owned=1
    fi
    tables=""
    if command -v nft >/dev/null 2>&1; then
        tables=$(nft list tables 2>/dev/null) || return 1
    elif [ "$owned" = 1 ]; then return 1; fi
    for af in 4 6; do
        family=ip; tool=iptables
        if [ "$af" = 6 ]; then family=ip6; tool=ip6tables; fi
        if grep -Fxq "table $family pd_port_forward" <<< "$tables"; then
            [ "$owned" = 1 ] || return 1
            listing=$(nft -a list table "$family" pd_port_forward 2>/dev/null) || return 1
            awk -v family="$family" '
                { sub(/[ \t]+# handle [0-9]+$/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "") }
                $0=="table " family " pd_port_forward {" { table++; next }
                /^chain (prerouting|forward|postrouting) \{$/ { if (++chains[$2]>1) bad=1; next }
                /^type nat hook prerouting priority (dstnat|-100); policy accept;$/ { next }
                /^type filter hook forward priority (-10|filter - 10); policy accept;$/ { next }
                /^type nat hook postrouting priority (srcnat|100); policy accept;$/ { next }
                /^}$/ || /^$/ { next }
                / comment "PD-proxy:(pf[0-9][0-9][0-9][0-9]|forward-established)"$/ { owned++; next }
                { bad=1 }
                END { exit (bad || table!=1 || !chains["prerouting"] || !chains["forward"] || !chains["postrouting"] || !owned) }
            ' <<< "$listing" || return 1
            printf -v "_PF_NFT$af" '%s' "$listing"
        fi
        if ! command -v "$tool" >/dev/null 2>&1; then continue; fi
        rules=$("$tool" -S 2>/dev/null) || return 1
        has=0; jump=0; chain=""
        while IFS= read -r line; do
            case "$line" in
                '-N PD_PORT_FORWARD') has=1 ;;
                '-A PD_PORT_FORWARD '*)
                    [[ "$line" =~ --comment[[:space:]]\"?PD-proxy:forward(-established|:pf[0-9]{4})\"?([[:space:]]|$) ]] || return 1
                    chain+="$line"$'\n' ;;
                *' -j PD_PORT_FORWARD'|*' -g PD_PORT_FORWARD'|*' -j PD_PORT_FORWARD '*|*' -g PD_PORT_FORWARD '*)
                    [ "${line//\"/}" = '-A FORWARD -m comment --comment PD-proxy:forward-jump -j PD_PORT_FORWARD' ] || return 1
                    jump=$((jump+1)) ;;
            esac
        done <<< "$rules"
        if [ "$has" = 1 ] || [ "$jump" != 0 ] || [ -n "$chain" ]; then
            [ "$owned" = 1 ] && [ "$has" = 1 ] && [ -n "$chain" ] && [ "$jump" -le 1 ] || return 1
            printf -v "_PF_XT$af" '%s' "$jump$chain"
        fi
    done
}

forward_assert_owned() {
    local dir unit file vendor
    dir=$(forward_dir); unit=$(forward_unit_file)
    forward_runtime_guard "$dir" || { err "转发资源所有权或查询结果无法确认，已停止"; return 1; }
    for file in "$unit" "$SYSTEMD_DIR/pd-forward-dns.service" "$SYSTEMD_DIR/pd-forward-dns.timer"; do
        [ ! -L "$file" ] && { [ ! -e "$file" ] || unit_is_pd_owned "$file"; } ||
            { err "转发 unit 所有权无法确认"; return 1; }
        for vendor in /lib/systemd/system /usr/lib/systemd/system; do
            [ ! -e "$vendor/${file##*/}" ] && [ ! -L "$vendor/${file##*/}" ] ||
                { err "发现同名系统 unit，请先处理冲突"; return 1; }
        done
    done
    file=$(forward_sysctl_file)
    [ ! -L "$file" ] && { [ ! -e "$file" ] || { [ -f "$file" ] && grep -Fxq '# PD-proxy owned resource' "$file"; }; } || return 1
    for file in "$dir"/rules "$dir"/active "$dir"/rules.nft "$dir"/apply.sh; do
        [ ! -L "$file" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } || return 1
    done
    if [ -d "$dir" ]; then
        for file in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
            [ -e "$file" ] || [ -L "$file" ] || continue
            case "${file##*/}" in rules|active|rules.nft|apply.sh|.pd-proxy-owned) ;;
                *) err "转发目录含未知文件，已停止"; return 1 ;;
            esac
        done
    fi
    [ ! -e "$dir/apply.sh" ] || grep -Fxq '# PD-proxy owned resource' "$dir/apply.sh" || return 1
    [ ! -e "$dir/rules.nft" ] || grep -Eq '^(# PD-proxy owned resource|table ip pd_port_forward \{)$' "$dir/rules.nft" || return 1
}

forward_rule_line() {
    local id="$1" rules
    rules=$(forward_rules_file)
    [ -f "$rules" ] || return 1
    awk -F'|' -v id="$id" '$1 == id { print; found=1; exit } END { exit found ? 0 : 1 }' "$rules"
}

forward_rule_count() {
    local rules
    rules=$(forward_rules_file)
    [ -f "$rules" ] || { echo 0; return 0; }
    awk -F'|' 'NF { n++ } END { print n+0 }' "$rules"
}

forward_enabled_count() {
    local rules
    rules=$(forward_rules_file)
    [ -f "$rules" ] || { echo 0; return 0; }
    awk -F'|' '$2 == "1" { n++ } END { print n+0 }' "$rules"
}

forward_next_id() {
    local n id rules
    rules=$(forward_rules_file)
    for ((n=1; n<=9999; n++)); do
        printf -v id 'pf%04d' "$n"
        if [ ! -f "$rules" ] || ! awk -F'|' -v id="$id" '$1 == id { found=1 } END { exit found ? 0 : 1 }' "$rules"; then
            echo "$id"
            return 0
        fi
    done
    err "端口转发数量已达到上限"
    return 1
}

forward_port_range_conflict() {
    local start="$1" end="$2" exclude="${3:-}" rules
    rules=$(forward_rules_file)
    [ -f "$rules" ] || return 1
    awk -F'|' -v start="$start" -v end="$end" -v exclude="$exclude" '
        $1!=exclude {n=split($4,p,"-"); if (p[1]+0<=end && p[n]+0>=start) found=1}
        END {exit !found}' "$rules"
}

forward_validate_rules_file() {
    local rules="${1:-$(forward_rules_file)}" id enabled proto listen target dest name family
    [ -f "$rules" ] && [ ! -L "$rules" ] || return 1
    awk -F'|' '
        NF!=7 && NF!=8 || (NF==8 && !$8) || ids[$1]++ || NR>100 {exit 1}
        {n=split($4,p,"-"); for(i=1;i<NR;i++) if (p[1]+0<=hi[i] && p[n]+0>=lo[i]) exit 2
         lo[NR]=p[1]+0; hi[NR]=p[n]+0}
    ' "$rules" || { err "转发记录格式、编号或入口端口段冲突（停用规则也保留端口，最多 100 条）"; return 1; }
    if [ -s "$rules" ] && [ -n "$(tail -c 1 "$rules")" ]; then err "转发文件末行不完整"; return 1; fi
    while IFS='|' read -r id enabled proto listen target dest name family; do
        forward_validate_id "$id" && [[ "$enabled" = [01] ]] && forward_validate_name "$name" &&
            forward_validate_proto "$proto" && forward_port_pair "$listen" "$dest" &&
            forward_validate_family "$target" "${family:-4}" || { err "转发记录无效，请核对字段和地址族"; return 1; }
    done < "$rules"
}

# 一次读取本机监听，避免为端口段逐端口调用 ss。转发间冲突由候选文件整体检查。
forward_check_ports() {
    local sockets id enabled proto listen rest start end busy
    sockets=$(ss -H -lntu 2>/dev/null) || { err "无法读取本机监听端口"; return 1; }
    while IFS='|' read -r id enabled proto listen rest; do
        [ "$enabled" = 1 ] || continue
        start="${listen%-*}"; end="${listen##*-}"
        if state_port_range_conflict "$start" "$end" "" protocols; then
            err "$id 入口 $listen 与本机代理协议冲突"; return 1
        fi
        busy=$(awk -v lo="$start" -v hi="$end" '{p=$5; sub(/^.*:/,"",p); if(p~/^[0-9]+$/ && p+0>=lo && p+0<=hi) {print p; exit}}' <<< "$sockets") || return 1
        [ -z "$busy" ] || { err "$id 入口端口 $busy 已有本机程序监听"; return 1; }
    done < "$1"
}

# 两个地址族各自生成 NAT 和过滤规则；端口偏移逐个展开，避免 NAT 随机选端口。
forward_render_nft() {
    local af family
    echo '# PD-proxy owned resource'
    for af in 4 6; do
        family=ip; [ "$af" != 6 ] || family=ip6
        awk -F'|' -v af="$af" -v f="$family" '
        $2==af {
            if (!n++) {
                print "table " f " pd_port_forward {"
                print "  chain prerouting {"
                print "    type nat hook prerouting priority dstnat; policy accept;"
            }
            key[n]=$1; proto[n]=$3; listen[n]=$4; addr[n]=$5; dest[n]=$6
            host=(af==6?"[" $5 "]":$5)
            m=split($4,a,"-"); k=split($6,b,"-")
            last=(k==1?a[1]:a[m])+0
            for (p=a[1]+0;p<=last;p++) {
                src=(k==1?$4:p)
                printf "    fib daddr type local %s dport %s dnat to %s:%d comment \"PD-proxy:%s\"\n",$3,src,host,b[1]+p-a[1],$1
            }
        }
        END {
            if (!n) exit
            print "  }"
            print "  chain forward {"
            print "    type filter hook forward priority -10; policy accept;"
            for(i=1;i<=n;i++) {
                matchport=" ct original proto-dst " listen[i]
                mark=" comment \"PD-proxy:" key[i] "\""
                print "    ct status dnat ct direction original " f " daddr " addr[i] " " proto[i] " dport " dest[i] matchport " counter accept" mark
                print "    ct status dnat ct direction reply " f " saddr " addr[i] " " proto[i] " sport " dest[i] matchport " counter accept" mark
            }
            print "  }"
            print "  chain postrouting {"
            print "    type nat hook postrouting priority srcnat; policy accept;"
            for(i=1;i<=n;i++)
                print "    ct status dnat " f " daddr " addr[i] " " proto[i] " dport " dest[i] " ct original proto-dst " listen[i] " masquerade comment \"PD-proxy:" key[i] "\""
            print "  }"
            print "}"
        }' "$1" || return 1
    done
}

# 只更新自有链。--noflush 保留其他链，已存在的入口跳转不重复插入。
forward_xt_rules() {
    local af="$1" active="$2" jump="$3" id fam proto listen addr dest rest dir fields
    echo '*filter'
    echo ':PD_PORT_FORWARD - [0:0]'
    [ "$jump" = 1 ] || echo '-I FORWARD 1 -m comment --comment PD-proxy:forward-jump -j PD_PORT_FORWARD'
    while IFS='|' read -r id fam proto listen addr dest rest; do
        [ "$fam" = "$af" ] || continue
        for dir in ORIGINAL REPLY; do
            if [ "$dir" = ORIGINAL ]; then fields="-d $addr --dport ${dest/-/:}"
            else fields="-s $addr --sport ${dest/-/:}"; fi
            printf '%s\n' "-A PD_PORT_FORWARD -p $proto $fields -m conntrack --ctstate DNAT --ctdir $dir --ctorigdstport ${listen/-/:} -m comment --comment PD-proxy:forward:$id -j ACCEPT"
        done
    done < "$active"
    echo COMMIT
}

forward_xt_sync() {
    local phase="$1" af="$2" active="$3" tool=iptables old="$_PF_XT4" restore
    if [ "$af" = 6 ]; then tool=ip6tables; old="$_PF_XT6"; fi
    if [ -n "$active" ] && grep -q "^[^|]*|$af|" "$active"; then
        restore="$tool-restore"
        command -v "$restore" >/dev/null || { echo "缺少 $restore" >&2; return 1; }
        if [ "$phase" = check ]; then
            forward_xt_rules "$af" "$active" "${old:0:1}" | "$restore" --noflush --test || return 1
        else
            forward_xt_rules "$af" "$active" "${old:0:1}" | "$restore" --noflush || return 1
        fi
    elif [ "$phase" = apply ] && [ -n "$old" ]; then
        if [ "${old:0:1}" = 1 ]; then
            "$tool" -D FORWARD -m comment --comment PD-proxy:forward-jump -j PD_PORT_FORWARD || return 1
        fi
        "$tool" -F PD_PORT_FORWARD && "$tool" -X PD_PORT_FORWARD || return 1
    fi
}

forward_kernel() {
    local af="$1" phase="$2" key=net.ipv4.ip_forward routes value
    if [ "$af" = 6 ]; then
        key=net.ipv6.conf.all.forwarding
        ip -6 -o addr show scope global | grep 'inet6 ' >/dev/null || { echo "缺少全局 IPv6 地址" >&2; return 1; }
    fi
    value=$(sysctl -n "$key") || return 1
    [ "$value" != 1 ] || return 0
    [ "$phase" != status ] || return 1
    if [ "$af" = 6 ]; then
        routes=$(ip -6 route show default) || return 1
        if [[ "$routes" = *"proto ra"* ]]; then
            echo "默认 IPv6 路由依赖 RA，请先确认路由器通告配置并安全开启 IPv6 转发" >&2
            return 1
        fi
    fi
    [ "$phase" != apply ] || sysctl -q -w "$key=1" || return 1
}

# 只改发生变化的 nft 规则。旧版本没有句柄、链布局不完整或全量清理时，
# 仅对已通过所有权检查的对应地址族在同一事务中换表。
forward_nft_batch() {
    local file="$1"
    {
        printf '%s\n%s\n%s\n' "$_PF_NFT4" "$_PF_NFT6" '---candidate---'
        if [ -n "$file" ]; then cat "$file" || return 1; fi
    } | awk '
        /^---candidate---$/ {new=1; next}
        /^table / {f=$2; if(!new) existing[f]=1; chain=""}
        !f || /^#/ || !NF {next}
        {
            if (new) {count[f]++; full[f,count[f]]=$0}
            handle=$NF
            if ($0 !~ /# handle [0-9]+$/) handle=""
            sub(/[ \t]+# handle [0-9]+$/,"")
            sub(/^[ \t]+/,"")
            if ($1=="chain") chain=$2
            if (!new && $1=="type") hooks[f]++
            if ($0 !~ / comment "PD-proxy:/) next
            sig=$0
            gsub(/counter packets [0-9]+ bytes [0-9]+/,"counter",sig)
            k=f SUBSEP chain SUBSEP sig
            if (!new) {
                if (!handle || old[k] || /forward-established/) rebuild[f]=1
                old[k]=handle; fam[k]=f; chains[k]=chain
            } else {
                want[k]=1; add[++n]=k
                command[k]="add rule " f " pd_port_forward " chain " " $0
            }
        }
        END {
            for (i=4; i<=6; i+=2) {
                f=(i==4?"ip":"ip6")
                if (!existing[f] || !count[f] || rebuild[f] || hooks[f]!=3) {
                    if (existing[f]) print "delete table " f " pd_port_forward"
                    for(j=1;j<=count[f];j++) print full[f,j]
                    continue
                }
                for (k in old) if (fam[k]==f && !want[k])
                    print "delete rule " f " pd_port_forward " chains[k] " handle " old[k]
                for (j=1;j<=n;j++) {
                    k=add[j]
                    if (index(k,f SUBSEP)==1 && !old[k]) print command[k]
                }
            }
        }'
}

forward_runtime_load() {
    local dir="$1" mode="$2" af active="" batch="" nft_file="$1/rules.nft"
    forward_runtime_guard "$dir" || { echo "端口转发所有权无法确认，拒绝修改" >&2; return 1; }
    if [ "$mode" = apply ]; then
        active="$dir/active"
        [ -f "$active" ] && [ ! -L "$active" ] && [ -f "$nft_file" ] && [ ! -L "$nft_file" ] || return 1
        grep -Fxq '# PD-proxy owned resource' "$nft_file" || return 1
    elif [ "$mode" != remove ]; then return 2; fi
    [ "$mode" = apply ] || nft_file=""
    batch=$(forward_nft_batch "$nft_file") || return 1
    if [ -n "$batch" ]; then nft -c -f - <<< "$batch" || return 1; fi
    for af in 4 6; do
        forward_xt_sync check "$af" "$active" || return 1
        if [ -n "$active" ] && grep -q "^[^|]*|$af|" "$active"; then
            forward_kernel "$af" check || return 1
        fi
    done
    for af in 4 6; do
        if [ -n "$active" ] && grep -q "^[^|]*|$af|" "$active"; then
            forward_kernel "$af" apply || return 1
        fi
    done
    # 同一 nft 事务提交两个地址族的变化。
    if [ -n "$batch" ]; then nft -f - <<< "$batch" || return 1; fi
    for af in 4 6; do forward_xt_sync apply "$af" "$active" || return 1; done
}

forward_generate_apply_script() {
    local dir nft_hash active_hash
    dir=$(forward_dir)
    nft_hash=$(sha256_file "$dir/rules.nft") && active_hash=$(sha256_file "$dir/active") || return 1
    [[ "$nft_hash" =~ ^[0-9a-f]{64}$ && "$active_hash" =~ ^[0-9a-f]{64}$ ]] || return 1
    {
        printf '%s\n' '#!/usr/bin/env bash' '# PD-proxy owned resource' 'set -euo pipefail'
        declare -f sha256_file forward_runtime_guard forward_xt_rules forward_xt_sync forward_kernel forward_nft_batch forward_runtime_load
        printf 'if [ "${1:-apply}" = apply ]; then\n'
        printf '    [ "$(sha256_file %q)" = %q ] || exit 1\n' "$dir/rules.nft" "$nft_hash"
        printf '    [ "$(sha256_file %q)" = %q ] || exit 1\n' "$dir/active" "$active_hash"
        echo fi
        printf 'forward_runtime_load %q "${1:-apply}"\n' "$(forward_dir)"
    } | atomic_write_file "$(forward_apply_file)" 700
}

# 按协议、方向、入口与目标核对转发项，不把计数值或 nft 输出缩进纳入比较。
forward_inventory() {
    awk '
    {sub(/[ \t]+# handle [0-9]+$/,"")}
    $1=="table" {family=$2}
    $1=="chain" {chain=$2}
    / comment "PD-proxy:pf/ {
        proto=port=addr=orig=direction=action=""
        for(i=1;i<=NF;i++) {
            if($i=="tcp" || $i=="udp") {proto=$i;port=$(i+2)}
            if($i=="dnat" && $(i+1)=="to") {addr=$(i+2);action="dnat"}
            if($i=="saddr" || $i=="daddr") addr=$(i+1)
            if($i=="proto-dst") orig=$(i+1)
            if($i=="direction") direction=$(i+1)
            if($i=="counter") action=($NF!="" && $(NF-2)=="accept"?"counter":"invalid")
            if($i=="masquerade") action=$i
        }
        print family,chain,$NF,proto,port,tolower(addr),orig,direction,action
    }' | LC_ALL=C sort
}

forward_xt_inventory() {
    awk '
        $1=="-A" && $2=="PD_PORT_FORWARD" {
            proto=addr=port=entry=dir=mark=verdict=state=""
            for(i=3;i<=NF;i++) {
                if($i=="-p") proto=$(i+1)
                if($i=="-s" || $i=="-d") {addr=$(i+1);sub(/\/(32|128)$/,"",addr); addr=$i tolower(addr)}
                if($i=="--dport" || $i=="--sport") port=$i $(i+1)
                if($i=="--ctdir") dir=$(i+1)
                if($i=="--ctstate") state=$(i+1)
                if($i=="--ctorigdstport") entry=$(i+1)
                if($i=="--comment") {mark=$(i+1);gsub(/"/,"",mark)}
                if($i=="-j") verdict=$(i+1)
            }
            print mark,proto,addr,port,entry,dir,state,verdict
        }' | LC_ALL=C sort
}

forward_check_live() {
    local dir="$1" af listing xt expected live
    forward_runtime_guard "$dir" || return 1
    [ -f "$dir/active" ] && [ ! -L "$dir/active" ] && [ -f "$dir/rules.nft" ] && [ ! -L "$dir/rules.nft" ] || return 1
    forward_validate_rules_file "$dir/rules" || return 1
    expected=$(forward_compile "$dir/rules" "$dir/active" restore) || return 1
    [ "$expected" = "$(cat "$dir/active")" ] || return 1
    forward_render_nft "$dir/active" | cmp -s - "$dir/rules.nft" || return 1
    expected=$(forward_inventory < "$dir/rules.nft") || return 1
    live=$(printf '%s\n%s\n' "$_PF_NFT4" "$_PF_NFT6" | forward_inventory) || return 1
    [ "$expected" = "$live" ] || return 1
    for af in 4 6; do
        listing="$_PF_NFT4"; xt="$_PF_XT4"
        if [ "$af" = 6 ]; then listing="$_PF_NFT6"; xt="$_PF_XT6"; fi
        if ! grep -q "^[^|]*|$af|" "$dir/active"; then
            [ -z "$listing$xt" ] || return 1
            continue
        fi
        [ -n "$listing" ] && [ "${xt:0:1}" = 1 ] && forward_kernel "$af" status || return 1
        expected=$(forward_xt_rules "$af" "$dir/active" 1 | forward_xt_inventory) || return 1
        live=$(forward_xt_inventory <<< "${xt:1}") || return 1
        [ "$expected" = "$live" ] || return 1
    done
}

forward_runtime_status() {
    local dir
    dir=$(forward_dir)
    if [ "$(forward_rule_count)" -eq 0 ]; then echo "未配置"; return 0; fi
    systemctl is-active --quiet pd-port-forward.service 2>/dev/null || { echo "需修复（服务未运行）"; return 1; }
    [ -f "$dir/active" ] || { echo "旧规则，请检查并修复"; return 1; }
    forward_check_live "$dir" 2>/dev/null || { echo "需修复（规则、入口或内核转发异常）"; return 1; }
    if forward_has_dns "$dir/active"; then
        systemctl is-active --quiet pd-forward-dns.timer 2>/dev/null || { echo "需修复（域名刷新未运行）"; return 1; }
        if systemctl is-failed --quiet pd-forward-dns.service 2>/dev/null; then
            echo "规则已加载，上次域名刷新失败，请查看服务日志"; return 1
        fi
    fi
    echo "规则已核对（启用 $(forward_enabled_count) 条）"
}

forward_traffic() {
    local af
    for af in ip ip6; do
        nft list table "$af" pd_port_forward 2>/dev/null || true
    done | awk '
        /counter packets .* bytes .* comment "PD-proxy:pf/ {
            id=$NF; gsub(/"|PD-proxy:/,"",id)
            for(i=1;i<NF;i++) if($i=="bytes") bytes[id]+=$(i+1)
        }
        END {for(id in bytes) printf "%s %.0f\n",id,bytes[id]}'
}

forward_has_dns() {
    awk -F'|' '$7 ~ /[A-Za-z]/ && $7 !~ /:/ {found=1} END{exit !found}' "$1"
}

forward_dns_timer() {
    local active="$1" timer="$SYSTEMD_DIR/pd-forward-dns.timer" service="$SYSTEMD_DIR/pd-forward-dns.service"
    if [ -n "$active" ] && forward_has_dns "$active"; then
        atomic_write_file "$service" 644 <<EOF || return 1
[Unit]
Description=PD-proxy: refresh forwarding addresses
After=network-online.target pd-port-forward.service

[Service]
Type=oneshot
ExecStart=$BASE_DIR/install.sh --forward-refresh
EOF
        atomic_write_file "$timer" 644 <<'EOF' || return 1
[Unit]
Description=PD-proxy: forwarding DNS timer

[Timer]
OnActiveSec=1min
OnUnitActiveSec=5min
AccuracySec=15s

[Install]
WantedBy=timers.target
EOF
        systemctl daemon-reload && systemctl enable --now pd-forward-dns.timer >/dev/null || return 1
    elif [ -e "$timer" ] || [ -e "$service" ]; then
        if [ -e "$timer" ]; then systemctl disable --now pd-forward-dns.timer >/dev/null || return 1; fi
        rm -f "$timer" "$service" && systemctl daemon-reload || return 1
    fi
}

forward_install_persistence() {
    local unit sysctl apply
    unit=$(forward_unit_file); sysctl=$(forward_sysctl_file); apply=$(forward_apply_file)
    # IPv6 在加载时核验 RA 路由后开启，避免开机时提前改变系统路由行为。
    if grep -q '^[^|]*|4|' "$(forward_dir)/active"; then
        printf '%s\n' '# PD-proxy owned resource' 'net.ipv4.ip_forward=1' | atomic_write_file "$sysctl" 644 || return 1
    elif [ -e "$sysctl" ]; then rm -f "$sysctl" || return 1; fi
    atomic_write_file "$unit" 644 <<EOF || return 1
[Unit]
Description=PD-proxy: port forwarding
Wants=network-online.target
After=network-online.target ufw.service docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$apply apply
ExecReload=$apply apply
ExecStop=$apply remove

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload && systemctl enable pd-port-forward.service >/dev/null || return 1
}

forward_apply_current() {
    local rules="$1" active="$2" dir action=start
    dir=$(forward_dir)
    forward_assert_owned && forward_prepare_dir || return 1
    atomic_write_file "$dir/rules" 600 < "$rules" || return 1
    atomic_write_file "$dir/active" 600 < "$active" || return 1
    forward_render_nft "$active" | atomic_write_file "$dir/rules.nft" 600 || return 1
    forward_generate_apply_script && forward_install_persistence || return 1
    if systemctl is-active --quiet pd-port-forward.service; then action=reload; fi
    systemctl "$action" pd-port-forward.service || return 1
    forward_check_live "$dir" || { err "实际转发表与预期不符"; return 1; }
    forward_dns_timer "$active" || return 1
    state_set_fields forward "status=installed" "rules=$(forward_rule_count)" "enabled=$(forward_enabled_count)" || return 1
}

forward_teardown() {
    local dir unit sysctl
    dir=$(forward_dir); unit=$(forward_unit_file); sysctl=$(forward_sysctl_file)
    forward_assert_owned || return 1
    if [ ! -d "$dir" ] && [ ! -f "$unit" ] && [ ! -f "$sysctl" ] &&
        [ ! -f "$SYSTEMD_DIR/pd-forward-dns.timer" ] && [ ! -f "$SYSTEMD_DIR/pd-forward-dns.service" ]; then return 0; fi
    forward_dns_timer "" || return 1
    if [ -f "$unit" ]; then
        systemctl disable --now pd-port-forward.service >/dev/null || return 1
    fi
    # 服务原本未运行时仍可能有残留。只删除通过所有权检查的资源。
    forward_runtime_load "$dir" remove || return 1
    rm -f "$unit" "$sysctl" && systemctl daemon-reload || return 1
    if [ -d "$dir" ]; then
        rm -f "$dir/rules" "$dir/active" "$dir/apply.sh" "$dir/rules.nft" || return 1
        rm -f "$dir/.pd-proxy-owned" && rmdir "$dir" || return 1
    fi
    state_del forward || return 1
}

# 候选文件与旧规则分离，DNS 失败不碰现网。回滚按已保存的地址执行，不再次依赖 DNS。
forward_commit_plan() {
    local candidate="$1" mode="$2" dir backup active rc=0 af tool
    dir=$(forward_dir)
    forward_validate_rules_file "$candidate" || return 1
    forward_check_ports "$candidate" || return 1
    mktemp_pd active
    forward_compile "$candidate" "$dir/active" "$mode" > "$active" || return 1
    if [ "$mode" = refresh ] && cmp -s "$dir/active" "$active"; then return 0; fi
    for af in 4 6; do
        grep -q "^[^|]*|$af|" "$active" || continue
        tool=iptables; [ "$af" = 4 ] || tool=ip6tables
        command -v "$tool" >/dev/null && command -v "$tool-restore" >/dev/null ||
            { err "请先安装 $tool 和 $tool-restore"; return 1; }
        forward_kernel "$af" check || return 1
    done
    make_recovery_dir backup || return 1
    cp -p "$dir/rules" "$backup/rules" || return 1
    # 从经过校验的声明重建旧计划，缓存只提供已核实的 DNS 地址。
    forward_compile "$backup/rules" "$dir/active" restore > "$backup/active" ||
        { err "无法确认旧目标地址，已停止变更"; return 1; }
    if [ -s "$candidate" ]; then
        forward_apply_current "$candidate" "$active" || rc=$?
    else
        forward_teardown || rc=$?
    fi
    [ "$rc" != 0 ] || return 0
    err "端口转发变更失败，正在恢复旧规则"
    if [ -s "$backup/rules" ]; then
        forward_apply_current "$backup/rules" "$backup/active" || retain_recovery "$backup"
    else
        forward_teardown || retain_recovery "$backup"
    fi
    return "$rc"
}

forward_change() {
    local action="$1" id="$2" expected="${3:-}" rules old="" line="" enabled=1 candidate mode=edit
    local name="${4:-}" proto="${5:-}" listen="${6:-}" host="${7:-}" dest="${8:-}" family="${9:-}"
    rules=$(forward_rules_file)
    if [ "$action" = refresh ]; then
        [ -s "$rules" ] || return 0
        awk -F'|' '$2==1 && $5 ~ /[a-zA-Z]/ && $5 !~ /:/ {found=1} END{exit !found}' "$rules" || return 0
    elif [ "$action" = repair ] && [ ! -s "$rules" ]; then
        warn "暂无需要修复的转发规则"; return 0
    fi
    forward_assert_owned || return 1
    if [ "$action" = add ]; then
        command -v nft >/dev/null 2>&1 || { err "缺少 nftables，无法创建转发"; return 1; }
        forward_prepare_dir || return 1
    fi
    forward_validate_rules_file "$rules" || return 1
    if [ -n "$id" ]; then
        forward_validate_id "$id" || return 1
        old=$(forward_rule_line "$id") || return 1
        [ "$expected" = "$old" ] || { err "规则已变化，请重新选择"; return 1; }
        IFS='|' read -r _ enabled _ <<< "$old"
    fi
    case "$action" in
        add|modify)
            if [ "$action" = add ]; then id=$(forward_next_id) || return 1; fi
            forward_validate_name "$name" && forward_validate_proto "$proto" && forward_port_pair "$listen" "$dest" &&
                forward_validate_family "$host" "$family" || return 1
            line="$id|$enabled|$proto|$listen|$host|$dest|$name|$family" ;;
        toggle)
            if [ "$enabled" = 1 ]; then enabled=0; else enabled=1; fi
            line="$id|$enabled|${old#*|*|}" ;;
        delete) ;;
        refresh|repair) mode="$action" ;;
        *) return 1 ;;
    esac
    mktemp_pd candidate
    PF_REPLACEMENT="$line" awk -F'|' -v id="$id" -v action="$action" '
        $1==id && action=="delete" {next}
        $1==id && (action=="toggle" || action=="modify") {print ENVIRON["PF_REPLACEMENT"]; next}
        {print}
        END {if(action=="add") print ENVIRON["PF_REPLACEMENT"]}
    ' "$rules" > "$candidate" || return 1
    forward_commit_plan "$candidate" "$mode" || return 1
    if [ "$action" != refresh ]; then
        info "端口转发已更新，实际可用性请用客户端验证"
        if [ ! -s "$candidate" ]; then info "保留当前内核转发开关，避免影响其他服务"; fi
    fi
}

forward_remove_all() {
    forward_teardown || return 1
    info "全部 PD-proxy 端口转发已删除"
}

# ============================================================
# 卸载全部
# ============================================================

cleanup_managed_system_resources() {
    local rc=0 owned expected actual bytes tmp unit script
    if [ "$(state_get system bbr_sysctl_owned 2>/dev/null || true)" = 1 ]; then
        if [ -f /etc/sysctl.d/99-pdproxy.conf ] && grep -q '^# PD-proxy owned resource$' /etc/sysctl.d/99-pdproxy.conf; then
            rm -f /etc/sysctl.d/99-pdproxy.conf || rc=1
            warn "已删除本脚本的 BBR sysctl 文件；当前运行时参数保持到重启或管理员重新加载 sysctl"
        else
            warn "BBR sysctl 文件已变化或缺失，无法安全自动恢复，已保留"
        fi
    elif [ -e /etc/sysctl.d/99-pdproxy.conf ]; then
        warn "未记录 /etc/sysctl.d/99-pdproxy.conf 所有权，已保留"
    fi
    if [ "$(state_get system tc_fq_applied 2>/dev/null || true)" = 1 ]; then
        warn "tc fq 属于运行时变更且安装前 qdisc 未知，无法安全自动恢复；当前设置保留到重启或管理员调整"
    fi

    unit="$SYSTEMD_DIR/pd-bbr-apply.service"; script=/usr/local/bin/pd-bbr-apply.sh
    if [ "$(state_get system bbr_persist_owned 2>/dev/null || true)" = 1 ]; then
        if unit_is_pd_owned "$unit" && grep -q '^# PD-proxy owned resource$' "$script" 2>/dev/null; then
            systemctl disable --now pd-bbr-apply.service >/dev/null 2>&1 || true
            rm -f "$unit" "$script" || rc=1
            systemctl daemon-reload >/dev/null 2>&1 || rc=1
        else
            warn "BBR 持久化 unit/脚本已变化，无法确认所有权，已保留"
        fi
    elif [ -e "$unit" ] || [ -e "$script" ]; then
        warn "未记录 BBR 持久化资源所有权，已保留"
    fi

    if [ "$(state_get system mss_owned 2>/dev/null || true)" = 1 ]; then
        if command -v iptables >/dev/null 2>&1; then
            if iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -m comment --comment PD-proxy:mss -j TCPMSS --clamp-mss-to-pmtu >/dev/null 2>&1; then
                iptables -t mangle -D FORWARD -p tcp --tcp-flags SYN,RST SYN -m comment --comment PD-proxy:mss -j TCPMSS --clamp-mss-to-pmtu || rc=1
            else
                warn "未找到带 PD-proxy 标记的 MSS rule；未标记规则所有权不可证明，已保留"
            fi
        else
            warn "缺少 iptables，无法安全清理本脚本的 MSS rule；已保留"
        fi
    fi

    if [ "$(state_get system speedtest_owned 2>/dev/null || true)" = 1 ]; then
        expected=$(state_get system speedtest_sha256 2>/dev/null || true)
        actual=$(sha256_file "$SPEEDTEST_BIN" 2>/dev/null || true)
        if [ -n "$expected" ] && [ "$actual" = "$expected" ]; then
            if [ ! -L "$SPEEDTEST_BIN" ] && [ -f "$SPEEDTEST_BIN" ]; then
                rm -f "$SPEEDTEST_BIN" || rc=1
            else
                rc=1
            fi
        else
            warn "speedtest 二进制已变化，无法确认仍是本脚本安装的版本，已保留"
        fi
    fi

    if [ "$(state_get system swap_owned 2>/dev/null || true)" = 1 ]; then
        expected=$(state_get system swap_bytes 2>/dev/null || true)
        bytes=$(stat -c%s /swapfile 2>/dev/null || echo "")
        if [ -f /swapfile ] && [ -n "$expected" ] && [ "$bytes" = "$expected" ] \
            && [ "$(grep -c '^/swapfile none swap sw 0 0$' /etc/fstab 2>/dev/null || true)" = 1 ]; then
            swapoff /swapfile >/dev/null 2>&1 || rc=1
            if [ "$rc" = 0 ]; then
                tmp=$(mktemp /etc/.fstab.pd.XXXXXX) || return 1
                awk '$0 != "/swapfile none swap sw 0 0" { print }' /etc/fstab > "$tmp" || { rm -f "$tmp"; return 1; }
                atomic_write_file /etc/fstab 644 < "$tmp" || rc=1
                rm -f "$tmp"
                [ "$rc" != 0 ] || rm -f /swapfile || rc=1
            fi
        else
            warn "swapfile 大小或 fstab 记录已变化，无法安全自动恢复，已保留"
        fi
    elif [ -e /swapfile ]; then
        warn "/swapfile 并非状态中记录的本脚本资源，已保留"
    fi

    if [ "$(state_get system xanmod_repo_owned 2>/dev/null || true)" = 1 ]; then
        if grep -q '^# PD-proxy owned resource$' /etc/apt/sources.list.d/xanmod-release.list 2>/dev/null; then
            rm -f /etc/apt/sources.list.d/xanmod-release.list || rc=1
        else
            warn "XanMod 源文件已变化，已保留"
        fi
    fi
    if [ "$(state_get system xanmod_key_owned 2>/dev/null || true)" = 1 ]; then
        expected=$(state_get system xanmod_key_sha256 2>/dev/null || true)
        actual=$(sha256_file /etc/apt/keyrings/xanmod-archive-keyring.gpg 2>/dev/null || true)
        if [ -n "$expected" ] && [ "$actual" = "$expected" ]; then
            rm -f /etc/apt/keyrings/xanmod-archive-keyring.gpg || rc=1
        else
            warn "XanMod keyring 已变化，已保留"
        fi
    fi
    if dpkg-query -W 'linux-xanmod*' >/dev/null 2>&1; then
        warn "XanMod 内核包不会由 remove-all 自动删除；自动删除当前/启动内核不安全"
    fi
    [ ! -e /etc/sysctl.conf.pdproxy.bak ] || warn "历史 /etc/sysctl.conf.pdproxy.bak 所有权不可证明，已保留"
    return "$rc"
}

remove_all() {
    echo -e "${RED}⚠ 即将卸载本脚本记录的代理协议、入口和可确认所有权的系统资源${RESET}"
    if [ "${PD_YES:-}" = "1" ] || [ "${1:-}" = "--yes" ]; then
        info "自动确认 (--yes)"
    else
        echo -n "确认？输入 yes: "
        read -r confirm || confirm=""
        [ "$confirm" = "yes" ] || { info "已取消"; return 0; }
    fi

    local proto failed=0 target entry
    if ! forward_remove_all; then
        err "端口转发清理失败；保留 PD-proxy 状态和入口以便重试"
        return 1
    fi
    for proto in $ALL_PROTOS; do
        if state_installed "$(pkey "$proto")"; then
            if ! uninstall_protocol "$proto"; then
                err "$(pname "$proto") 卸载失败；保留 PD-proxy 状态和入口以便重试"
                failed=1
            fi
        elif [ -e "$(pdir "$proto")" ] || [ -L "$(pdir "$proto")" ] \
            || [ -e "$SYSTEMD_DIR/$(psvc "$proto").service" ] || [ -L "$SYSTEMD_DIR/$(psvc "$proto").service" ]; then
            err "发现状态外的 $(pname "$proto") 资源，拒绝猜测所有权或删除"
            failed=1
        fi
    done
    if ! state_installed snell && { [ -e /opt/shadowtls ] || [ -L /opt/shadowtls ] \
        || [ -e "$SYSTEMD_DIR/shadowtls-snell.service" ] || [ -L "$SYSTEMD_DIR/shadowtls-snell.service" ]; }; then
        err "发现状态外的 ShadowTLS 资源，拒绝删除"
        failed=1
    fi
    if ! state_installed hy2 && { [ -e "$SYSTEMD_DIR/pd-hy2-hop.service" ] || [ -L "$SYSTEMD_DIR/pd-hy2-hop.service" ]; }; then
        err "发现状态外的 HY2 hop unit，拒绝删除"
        failed=1
    fi
    [ "$failed" -eq 0 ] || return 1
    cleanup_managed_system_resources || return 1

    if [ -L "$INSTALLED_BIN" ]; then
        target=$(readlink "$INSTALLED_BIN")
        [ "$target" = "$BASE_DIR/install.sh" ] || { err "拒绝删除目标未知的 pd 符号链接: $INSTALLED_BIN -> $target"; return 1; }
        rm -f "$INSTALLED_BIN" || return 1
    elif [ -e "$INSTALLED_BIN" ]; then
        err "拒绝删除非本脚本所有的入口: $INSTALLED_BIN"
        return 1
    fi

    [ ! -L "$BASE_DIR" ] || { err "拒绝删除符号链接状态目录: $BASE_DIR"; return 1; }
    if [ -d "$BASE_DIR" ]; then
        for entry in "$BASE_DIR"/* "$BASE_DIR"/.[!.]* "$BASE_DIR"/..?*; do
            [ -e "$entry" ] || continue
            case "$(basename "$entry")" in
                update-history)
                    [ ! -L "$entry" ] && [ -f "$entry" ] && [ "$(head -n 1 "$entry")" = '# PD-proxy update history' ] \
                        || { err "无法确认更新历史文件所有权"; return 1; }
                    rm -f "$entry" || return 1 ;;
                state|install.sh|export.conf|.pd-proxy-owned|.snell-version-*|.snell-v4-version-*) rm -f "$entry" || return 1 ;;
                *) err "状态目录含未知资源，拒绝递归删除: $entry"; return 1 ;;
            esac
        done
        rmdir "$BASE_DIR" || { err "状态目录非空，已保留: $BASE_DIR"; return 1; }
    fi
    info "PD-proxy 管理且所有权可确认的资源已卸载；上述保留项需管理员复核"
    return 0
}

# ============================================================
# 入口
# ============================================================

# 交互式协议选择
pick_proto() {
    local action="$1" func="$2" mode="${3:-read}"
    echo ""
    echo "选择要${action}的协议:"
    local -a _picks=()
    for p in $ALL_PROTOS; do
        if state_installed "$(pkey "$p")"; then
            _picks+=("$p")
            echo "  ${#_picks[@]}) $(pname "$p")"
        fi
    done
    [ ${#_picks[@]} -eq 0 ] && { warn "没有已安装的协议"; return; }
    echo -n "选择: "
    read -r pick
    [ "$pick" -ge 1 ] 2>/dev/null || { warn "无效选择"; return; }
    local target="${_picks[$((pick - 1))]:-}"
    [ -n "$target" ] || { warn "无效选择"; return; }
    if [ "$mode" = write ]; then
        run_write_locked "$func" "$target"
    else
        "$func" "$target"
    fi
}

run_export() {
    detect_os; detect_arch; get_ip
    mkdir -p "$BASE_DIR"
    local tmp
    tmp=$(mktemp "$BASE_DIR/.export.XXXXXX") || return 1
    chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
    {
        echo "# PD-proxy 导出 — $(date)"
        for p in $ALL_PROTOS; do
            if state_installed "$(pkey "$p")"; then
                echo ""
                echo "# $(pname "$p")"
                show_config_only "$p" || { rm -f "$tmp"; return 1; }
            fi
        done
    } > "$tmp" || { rm -f "$tmp"; return 1; }
    atomic_write_file "$BASE_DIR/export.conf" 600 < "$tmp" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    info "配置已导出到 $BASE_DIR/export.conf"
}

declare -a _DOCTOR_IDS=() _DOCTOR_STATUS=() _DOCTOR_MESSAGES=()
_DOCTOR_FAILED=0

doctor_add() {
    local id="$1" status="$2" message="$3"
    _DOCTOR_IDS+=("$id")
    _DOCTOR_STATUS+=("$status")
    _DOCTOR_MESSAGES+=("$message")
    [ "$status" != fail ] || _DOCTOR_FAILED=1
}

doctor_firewall() {
    local key="$1" backend spec transport owned check4=0 check6=0 failed=0
    backend=$(state_get "$key" fw_backend 2>/dev/null || true)
    spec=$(state_get "$key" fw_spec 2>/dev/null || true)
    transport=$(state_get "$key" fw_proto 2>/dev/null || true)
    owned=$(state_get "$key" fw_owned 2>/dev/null || true)
    case "$backend" in
        none) doctor_add "${key}.firewall" warn "未检测到本机防火墙后端，请检查云防火墙 ${spec}/${transport}" ;;
        ufw)
            if command -v ufw >/dev/null 2>&1 && ufw_rule_exists "${spec}/${transport}"; then
                doctor_add "${key}.firewall" ok "ufw 规则存在（owned=${owned:-no}）"
            else
                doctor_add "${key}.firewall" fail "状态记录的 ufw 规则不存在"
            fi ;;
        iptables)
            # Empty ownership is the legacy IPv4-only state.  Otherwise verify
            # every family explicitly recorded as owned, and no unrecorded one.
            [ -n "$owned" ] || check4=1
            [[ ",$owned," == *,iptables4,* ]] && check4=1
            [[ ",$owned," == *,iptables6,* ]] && check6=1
            if [ "$check4" = 0 ] && [ "$check6" = 0 ]; then
                doctor_add "${key}.firewall" fail "iptables 所有权记录无效: $owned"
                return
            fi
            if [ "$check4" = 1 ]; then
                command -v iptables >/dev/null 2>&1 \
                    && iptables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1 \
                    || failed=1
            fi
            if [ "$check6" = 1 ]; then
                command -v ip6tables >/dev/null 2>&1 \
                    && ip6tables -C INPUT -p "$transport" --dport "$spec" -j ACCEPT >/dev/null 2>&1 \
                    || failed=1
            fi
            if [ "$failed" = 0 ]; then
                doctor_add "${key}.firewall" ok "iptables 规则存在（owned=${owned:-legacy-ipv4}）"
            else
                doctor_add "${key}.firewall" fail "状态记录的 iptables 规则不存在（owned=${owned:-legacy-ipv4}）"
            fi ;;
        *) doctor_add "${key}.firewall" warn "缺少可核验的防火墙状态" ;;
    esac
}

doctor_protocol() {
    local proto="$1" key svc public_svc dir bin port transport active=0 port_valid=0 listening=0
    local recorded4 recorded6 actual4=0 actual6=0 probe4 probe6 family_confirmed=0
    key=$(pkey "$proto"); svc=$(psvc "$proto"); dir=$(pdir "$proto"); bin=$(pbin "$proto")
    public_svc="$svc"
    state_installed "$key" || return 0
    if [ -d "$dir" ] && [ -x "$bin" ] && unit_is_pd_owned "$SYSTEMD_DIR/${svc}.service"; then
        doctor_add "${key}.state" ok "状态、目录、二进制和 unit 一致"
    else
        doctor_add "${key}.state" fail "installed 状态与目录/二进制/unit 不一致"
    fi
    systemctl is-active --quiet "$svc" 2>/dev/null && active=1
    [ "$active" = 1 ] && doctor_add "${key}.service" ok "$svc 正在运行" \
        || doctor_add "${key}.service" fail "$svc 未运行"
    port=$(state_get "$key" port 2>/dev/null || true)
    transport=$(protocol_transport "$proto")
    [ "$proto" = snell ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && public_svc=shadowtls-snell
    if [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ]; then
        port_valid=1
    fi
    if [ "$port_valid" = 1 ] && [ "$active" = 1 ] && service_port_listening "$port" "$transport" "$public_svc"; then
        listening=1
        doctor_add "${key}.listen" ok "$port/$transport 由 $public_svc 监听"
    else
        doctor_add "${key}.listen" fail "端口状态无效或未由 $public_svc 监听"
    fi
    recorded4=$(state_get "$key" listen_ipv4 2>/dev/null || true)
    recorded6=$(state_get "$key" listen_ipv6 2>/dev/null || true)
    if [ "$(id -u)" = 0 ] && [ "$active" = 1 ] && [ "$port_valid" = 1 ] && [ "$listening" = 1 ]; then
        if probe4=$(service_port_family_probe "$port" "$transport" "$public_svc" ipv4) \
            && probe6=$(service_port_family_probe "$port" "$transport" "$public_svc" ipv6); then
            actual4=$probe4
            actual6=$probe6
            family_confirmed=1
        fi
    fi
    if [[ "$recorded4" =~ ^[01]$ ]] && [[ "$recorded6" =~ ^[01]$ ]]; then
        if [ "$family_confirmed" = 0 ]; then
            doctor_add "${key}.family" warn "无法可靠确认监听族（记录 IPv4=${recorded4} IPv6=${recorded6}）"
        elif [ "$recorded4" = "$actual4" ] && [ "$recorded6" = "$actual6" ]; then
            doctor_add "${key}.family" ok "监听族与状态一致（IPv4=${actual4} IPv6=${actual6}）"
        else
            doctor_add "${key}.family" fail "监听族与状态不一致（记录 IPv4=${recorded4} IPv6=${recorded6}；实际 IPv4=${actual4} IPv6=${actual6}）"
        fi
    else
        doctor_add "${key}.family" warn "监听族状态缺失或无效（记录 IPv4=${recorded4:-?} IPv6=${recorded6:-?}）"
    fi
    doctor_add "${key}.proxy" warn "尚未执行真实客户端代理验收；服务和监听正常不代表代理可用"
    doctor_firewall "$key"
    doctor_protocol_extra "$proto" "$port"
    if [ "$proto" = snell ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
        local inner_addr inner_port
        inner_addr=$(unit_arg_value --server "$SYSTEMD_DIR/shadowtls-snell.service" 2>/dev/null || true)
        inner_port=${inner_addr##*:}
        if systemctl is-active --quiet shadowtls-snell 2>/dev/null \
            && service_port_listening "$port" tcp shadowtls-snell \
            && [[ "$inner_port" =~ ^[0-9]+$ ]] && service_port_listening "$inner_port" tcp snell; then
            doctor_add shadowtls.layer ok "Snell 与 ShadowTLS 外层均运行"
        else
            doctor_add shadowtls.layer fail "Snell 内层或 ShadowTLS 外层未运行/监听"
        fi
    fi
    if [ "$proto" = anytls ]; then
        local backend cfg cert key cert_mode domain
        backend=$(anytls_backend 2>/dev/null || echo unknown)
        doctor_add anytls.backend ok "AnyTLS 后端: $backend"
        if [ "$backend" = sing-box ]; then
            cfg="$(pdir anytls)/config.json"
            cert=$(cat "$(pdir anytls)/.cert" 2>/dev/null || true)
            key=$(cat "$(pdir anytls)/.key" 2>/dev/null || true)
            cert_mode=$(cat "$(pdir anytls)/.cert_mode" 2>/dev/null || true)
            domain=$(cat "$(pdir anytls)/.domain" 2>/dev/null || true)
            if [ -s "$cfg" ] && [ -x "$bin" ] && "$bin" check -c "$cfg" >/dev/null 2>&1; then
                doctor_add anytls.config ok "sing-box 配置校验通过"
            else
                doctor_add anytls.config fail "sing-box 配置缺失或校验失败"
            fi
            if [ -s "$cert" ] && [ -s "$key" ]; then
                doctor_add anytls.cert ok "证书文件存在（mode=${cert_mode:-unknown} domain=${domain:-unknown}）"
                if command -v openssl >/dev/null 2>&1; then
                    if openssl x509 -checkend 1209600 -noout -in "$cert" >/dev/null 2>&1; then
                        doctor_add anytls.cert_expiry ok "证书 14 天内不会过期"
                    else
                        doctor_add anytls.cert_expiry warn "证书可能在 14 天内过期或无法解析"
                    fi
                fi
            else
                doctor_add anytls.cert fail "证书或私钥路径缺失/不可读"
            fi
        fi
    fi
    if [ "$proto" = hy2 ]; then
        local hop
        hop=$(state_get hy2 hop 2>/dev/null || true)
        if [ "${hop:-0}" -ge 3 ] 2>/dev/null; then
            if systemctl is-active --quiet pd-hy2-hop 2>/dev/null && hy2_hop_preflight 2>/dev/null \
                && [ "${_HY2_HOP_PRESENT:-0}" = 1 ]; then
                if grep -q '^ExecStop=-' "$SYSTEMD_DIR/pd-hy2-hop.service"; then
                    doctor_add hy2.hop warn "旧版 HY2 跳跃表符合记录，可在维护窗口用 pd --restart hy2 启用规则保护"
                else
                    doctor_add hy2.hop ok "HY2 跳跃服务、规则所有权与端口范围一致"
                fi
            else
                doctor_add hy2.hop fail "HY2 跳跃服务、规则所有权或端口范围无法确认"
            fi
        fi
    fi
}

doctor_run() {
    local json="${1:-0}" os_id="unknown" arch_raw systemd_state="" i comma
    _DOCTOR_IDS=(); _DOCTOR_STATUS=(); _DOCTOR_MESSAGES=(); _DOCTOR_FAILED=0
    if [ "$(id -u)" = 0 ]; then
        doctor_add privileges ok "root 可读取受限状态、unit 和 socket 进程信息"
    else
        doctor_add privileges warn "非 root 运行；受限状态、journal 和 socket 进程信息可能不可见"
    fi
    [ -r /etc/os-release ] && os_id=$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"' | head -1)
    case "$os_id" in debian|ubuntu) doctor_add os ok "支持的系统: $os_id" ;; *) doctor_add os fail "不支持的系统: $os_id" ;; esac
    arch_raw=$(uname -m 2>/dev/null || echo unknown)
    case "$arch_raw" in x86_64|amd64|aarch64|arm64) doctor_add arch ok "支持的架构: $arch_raw" ;; *) doctor_add arch fail "不支持的架构: $arch_raw" ;; esac
    if command -v systemctl >/dev/null 2>&1; then
        systemd_state=$(systemctl is-system-running 2>/dev/null || true)
        case "$systemd_state" in running|degraded) doctor_add systemd ok "systemd: $systemd_state" ;; *) doctor_add systemd fail "systemd 不可用: ${systemd_state:-unknown}" ;; esac
    else
        doctor_add systemd fail "缺少 systemctl"
    fi
    get_ip
    if [ -n "${PUBLIC_HOST:-}" ] || [ -n "${IP:-}" ] || [ -n "${IP6:-}" ]; then
        doctor_add public_ip ok "公网端点可用（host=${PUBLIC_HOST:-none} IPv4=${IP:-none} IPv6=${IP6:-none}）"
    else
        doctor_add public_ip warn "未得到一致的公网地址；配置输出将被拒绝"
    fi
    for i in $ALL_PROTOS; do doctor_protocol "$i"; done
    if [ -s "$(forward_rules_file)" ]; then
        local pf_result
        if pf_result=$(forward_runtime_status); then doctor_add forward ok "$pf_result"
        else doctor_add forward fail "$pf_result"; fi
    fi
    if [ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)" = bbr ]; then
        doctor_add bbr ok "BBR 正在运行"
    else
        doctor_add bbr warn "BBR 未运行"
    fi
    if [ "$json" = 1 ]; then
        printf '{"version":"%s","ok":%s,"checks":[' "$VERSION" "$([ "$_DOCTOR_FAILED" = 0 ] && echo true || echo false)"
        comma=""
        for ((i=0; i<${#_DOCTOR_IDS[@]}; i++)); do
            printf '%s{"id":"%s","status":"%s","message":"%s"}' "$comma" \
                "$(json_escape "${_DOCTOR_IDS[$i]}")" "${_DOCTOR_STATUS[$i]}" "$(json_escape "${_DOCTOR_MESSAGES[$i]}")"
            comma=,
        done
        printf ']}\n'
    else
        echo "PD-proxy doctor v$VERSION（只读）"
        for ((i=0; i<${#_DOCTOR_IDS[@]}; i++)); do
            printf '%-5s %-20s %s\n' "${_DOCTOR_STATUS[$i]}" "${_DOCTOR_IDS[$i]}" "${_DOCTOR_MESSAGES[$i]}"
        done
    fi
    [ "$_DOCTOR_FAILED" = 0 ]
}

doctor_protocol_extra() {
    local proto="$1" port="${2:-}" backend pass conf cert keyfile
    case "$proto" in
        snell)
            conf="$(pdir snell)/snell.conf"
            if [ -r "$conf" ] && [ -n "$(conf_value psk "$conf" 2>/dev/null || true)" ]; then
                doctor_add snell.config ok "snell.conf 可读且 PSK 存在"
                if [ "$(snell_installed_major)" = 6 ] && [ "$(snell_current_mode)" = unsafe-raw ]; then
                    doctor_add snell.mode warn "unsafe-raw 未启用 Snell 加密。使用 ShadowTLS 的旧节点可在 Snell 深入管理 [11] 迁移到 unshaped"
                fi
            else
                doctor_add snell.config fail "snell.conf 或 PSK 缺失"
            fi
            ;;
        hy2)
            conf="$(pdir hy2)/config.yaml"
            if [ -r "$conf" ] && [ -n "$(yaml_value password "$conf" 2>/dev/null || true)" ]; then
                doctor_add hy2.config ok "config.yaml 可读且 password 存在"
            else
                doctor_add hy2.config fail "config.yaml 或 password 缺失"
            fi
            ;;
        vless)
            local base VL_DEST VL_NAMES VL_FP reason
            base=$(pdir vless)
            if [ -L "$base" ] || ! unit_is_pd_owned "$SYSTEMD_DIR/xray.service" || ! vless_read_profile "$base"; then
                doctor_add vless.config fail "VLESS 文件、目标、SNI、指纹或服务归属异常"
                return 0
            fi
            if vless_test_config "$(pbin vless)" "$base/config.json" 2>/dev/null; then
                doctor_add vless.config ok "Xray 原生配置校验通过"
            else
                doctor_add vless.config fail "Xray 配置校验失败或超时"
            fi
            if ! command -v jq >/dev/null 2>&1; then
                doctor_add vless.profile warn "缺少 jq，未核对服务端和客户端设置"
            elif vless_check_profile "$base" "$port"; then
                doctor_add vless.profile ok "端口、Vision、目标、SNI 与认证标识检查通过"
            else
                doctor_add vless.profile fail "VLESS 配置与客户端记录不一致或不符合单入站格式"
            fi
            if reason=$(RED= RESET= vless_probe_target "$VL_DEST" "${VL_NAMES%%,*}" 2>&1); then
                doctor_add vless.target ok "目标 TLS 1.3、证书和 HTTP/2 检查通过"
            else
                doctor_add vless.target warn "目标预检未通过：$reason"
            fi ;;
        anytls)
            pass=$(cat "$(pdir anytls)/.password" 2>/dev/null || true)
            [ -n "$pass" ] && doctor_add anytls.credential ok "AnyTLS 密码存在" \
                || doctor_add anytls.credential fail "AnyTLS 密码缺失"
            backend=$(anytls_backend 2>/dev/null || echo unknown)
            if [ "$backend" = sing-box ]; then
                conf="$(pdir anytls)/config.json"
                cert=$(cat "$(pdir anytls)/.cert" 2>/dev/null || true)
                keyfile=$(cat "$(pdir anytls)/.key" 2>/dev/null || true)
                if [ -r "$conf" ] && [ -x "$(pbin anytls)" ] && "$(pbin anytls)" check -c "$conf" >/dev/null 2>&1; then
                    doctor_add anytls.singbox_config ok "sing-box 配置校验通过"
                else
                    doctor_add anytls.singbox_config fail "sing-box 配置缺失或校验失败"
                fi
                if [ -r "$cert" ] && [ -r "$keyfile" ]; then
                    doctor_add anytls.certificate ok "证书与私钥路径可读"
                else
                    doctor_add anytls.certificate fail "证书或私钥路径不可读"
                fi
            elif [ "$backend" = anytls-go ]; then
                [ -x "$(pbin anytls)" ] && doctor_add anytls.legacy ok "anytls-go legacy 二进制存在" \
                    || doctor_add anytls.legacy fail "anytls-go legacy 二进制缺失"
            else
                doctor_add anytls.backend fail "AnyTLS 后端无法识别: $backend"
            fi
            ;;
    esac
}

pd_static_self_test() {
    local rc=0 p fn key svc dir bin transport
    register_protocols
    for p in snell hy2 vless anytls; do
        key=$(pkey "$p" 2>/dev/null || true)
        svc=$(psvc "$p" 2>/dev/null || true)
        dir=$(pdir "$p" 2>/dev/null || true)
        bin=$(pbin "$p" 2>/dev/null || true)
        transport=$(protocol_transport "$p" 2>/dev/null || true)
        if [ -z "$key" ] || [ -z "$svc" ] || [ -z "$dir" ] || [ -z "$bin" ] || [ -z "$transport" ]; then
            err "self-test: $p 元数据不完整"
            rc=1
        fi
    done
    for fn in \
        resolve_proto protocol_transport port_var_name validate_port validate_hostname validate_hostport \
        state_get state_set state_del state_installed \
        write_systemd register_and_start install_protocol uninstall_protocol upgrade_protocol restart_service stop_service start_service \
        snell_get_version snell_download snell_configure snell_output snell_installed_major snell_migrate_shadowtls_mode \
        snell_switch_direct_mode snell_prepare_mode_config menu_snell_direct_mode \
        hy2_get_version hy2_download hy2_configure hy2_output validate_hy2_hop \
        vless_get_version vless_download vless_configure vless_output vless_test_config vless_probe_target vless_reconfigure menu_vless_edit \
        anytls_backend anytls_get_version anytls_download anytls_configure anytls_service_args anytls_output \
        forward_change forward_runtime_load forward_compile forward_check_live menu_forwarding \
        github_release_version release_failure_hint transaction_restore retain_recovery menu_config_output \
        check_updates inspect_update menu_update_center manager_latest_version stage_protocol_binary shadowtls_installed_version \
        doctor_run doctor_protocol doctor_protocol_extra; do
        if ! declare -F "$fn" >/dev/null 2>&1; then
            err "self-test: 缺少函数 $fn"
            rc=1
        fi
    done
    resolve_proto hysteria2 >/dev/null 2>&1 || { err "self-test: hysteria2 别名失效"; rc=1; }
    [ "$(protocol_transport hy2 2>/dev/null || true)" = udp ] || { err "self-test: hy2 transport 应为 udp"; rc=1; }
    [ "$(protocol_transport snell 2>/dev/null || true)" = tcp ] || { err "self-test: snell transport 应为 tcp"; rc=1; }
    snell_validate_major 4 >/dev/null 2>&1 && snell_validate_major 5 >/dev/null 2>&1 && snell_validate_major 6 >/dev/null 2>&1 \
        || { err "self-test: Snell 大版本校验失败"; rc=1; }
    validate_port 443 PD_SELF_TEST_PORT >/dev/null 2>&1 || { err "self-test: 端口校验失败"; rc=1; }
    [ "$rc" -eq 0 ] && info "PD-proxy 静态自检通过（不改系统状态）"
    return "$rc"
}

# ============================================================
# 交互菜单系统（二级菜单 + 协议配置子菜单）
# ============================================================

# ---- ShadowTLS交互配置 ----
menu_prompt_shadowtls_options() {
    local preserve="${1:-0}" current_values="" current_pass="" current_sni="" current_proto="3"
    local sni_c sni_custom tls_v pass_input
    if [ "$preserve" = 1 ]; then
        current_values=$(snell_shadowtls_unit_values 2>/dev/null || true)
        current_pass=$(printf '%s\n' "$current_values" | sed -n '1p')
        current_sni=$(printf '%s\n' "$current_values" | sed -n '2p'); current_sni="${current_sni%:*}"
        current_proto=$(printf '%s\n' "$current_values" | sed -n '3p')
        [ -n "$current_sni" ] || current_sni="www.microsoft.com"
        [ -n "$current_proto" ] || current_proto=3
    else
        current_sni="${PD_OPT_SNELL_TLS_SNI:-www.microsoft.com}"
    fi
    ui_page 'ShadowTLS / 伪装 SNI'
    ui_pair 1 www.microsoft.com 2 www.apple.com
    ui_pair 3 cloudflare.com 4 自定义
    ui_nav
    ui_prompt "回车保留 ${current_sni}"
    menu_choice sni_c "1 2 3 4 keep B" "keep" || return $?
    case "$sni_c" in
        1) PD_OPT_SNELL_TLS_SNI="www.microsoft.com" ;;
        2) PD_OPT_SNELL_TLS_SNI="www.apple.com" ;;
        3) PD_OPT_SNELL_TLS_SNI="cloudflare.com" ;;
        4) menu_field sni_custom "SNI" "$current_sni" validate_hostname "SNI" || return $?; PD_OPT_SNELL_TLS_SNI="$sni_custom" ;;
        *) PD_OPT_SNELL_TLS_SNI="$current_sni" ;;
    esac
    printf '  ShadowTLS版本 [%s；可选 2/3]: ' "$current_proto"
    menu_choice tls_v "2 3 B" "$current_proto" || return $?
    case "$tls_v" in 2) PD_OPT_SNELL_TLS_VERSION="v2" ;; "") PD_OPT_SNELL_TLS_VERSION="v${current_proto}" ;; *) PD_OPT_SNELL_TLS_VERSION="v3" ;; esac
    if [ "$preserve" = 1 ]; then
        echo -ne "  新密码（留空保持原密码）: "
        IFS= read -rs pass_input || { echo ""; _PD_MENU_CANCELLED=1; return 2; }; echo ""
        PD_OPT_SNELL_TLS_PASS="${pass_input:-$current_pass}"
    else
        echo -ne "  自定义密码（留空自动生成）: "
        IFS= read -rs pass_input || { echo ""; _PD_MENU_CANCELLED=1; return 2; }; echo ""
        PD_OPT_SNELL_TLS_PASS="$pass_input"
    fi
}

# ---- Snell安装子菜单 ----
menu_snell_config() {
    local cc
    while true; do
        ui_page 'Snell / 协议版本'
        ui_option 1 'Snell v4'
        ui_option 2 'Snell v5' "$CYAN" 稳定版
        ui_option 3 'Snell v6' "$CYAN" 允许预发布版
        ui_nav
        ui_prompt '请选择 [2]'
        menu_choice cc "1 2 3 B" "2" || return $?
        case "$cc" in
            1) PD_OPT_SNELL_MAJOR=4; break ;;
            3) PD_OPT_SNELL_MAJOR=6; PD_OPT_SNELL_V6_MODE=default; break ;;
            [Bb]) return 1 ;;
            [Qq]) info "再见 👋"; exit 0 ;;
            *) PD_OPT_SNELL_MAJOR=5; break ;;
        esac
    done
    ui_page "Snell v${PD_OPT_SNELL_MAJOR} / 连接方式"
    if [ "$PD_OPT_SNELL_MAJOR" = 6 ]; then
        ui_option 1 '直连' "$CYAN" 'default，保留加密'
        ui_option 2 'ShadowTLS' "$CYAN" 'unshaped，保留加密'
    else
        ui_option 1 直连
        ui_option 2 ShadowTLS "$CYAN" 后续可关闭
    fi
    ui_nav
    ui_prompt '请选择 [1]'
    menu_choice cc "1 2 B" "1" || return $?
    case "$cc" in
        2) PD_OPT_SNELL_MODE=shadowtls; menu_prompt_shadowtls_options 0 || return $? ;;
        *) PD_OPT_SNELL_MODE=standard ;;
    esac
    prompt_protocol_port snell || return $?
    run_write_locked install_protocol snell
}

# ---- HY2 配置子菜单 ----
menu_hy2_config() {
    local hy2_range
    while true; do
        ui_page 'Hysteria2 / 端口模式'
        ui_option 1 单端口 "$CYAN" 标准
        ui_option 2 '3 端口跳跃'
        ui_option 3 '5 端口跳跃' "$CYAN" 推荐
        ui_option 4 自定义跳跃范围 "$CYAN" '起始端口-结束端口'
        ui_nav
        ui_prompt '请选择 [1]'
        menu_choice cc "1 2 3 4 B" "1" || return $?
        case "$cc" in
            1) PD_OPT_HY2_HOP=0; PD_OPT_HY2_HOP_RANGE=""; prompt_protocol_port hy2 || return $?; break ;;
            2) PD_OPT_HY2_HOP=3; PD_OPT_HY2_HOP_RANGE=""; prompt_protocol_port hy2 || return $?; break ;;
            3) PD_OPT_HY2_HOP=5; PD_OPT_HY2_HOP_RANGE=""; prompt_protocol_port hy2 || return $?; break ;;
            4)
                menu_field hy2_range "跳跃范围 (例如 30000-30100)" "" apply_hy2_hop_range || return $?
                apply_hy2_hop_range "$hy2_range"
                break ;;
            [Bb]) return 1 ;;
            [Qq]) info "再见 👋"; exit 0 ;;
            *) warn "无效选择" ;;
        esac
    done
    run_write_locked install_protocol hy2 || return $?
    return 0
}

# ---- VLESS 配置子菜单 ----
menu_vless_config() {
    local cc fp_c
    while true; do
        ui_page 'VLESS Reality / 伪装目标'
        ui_option 1 addons.mozilla.org
        ui_option 2 www.microsoft.com
        ui_option 3 swdist.apple.com
        ui_option 4 dl.google.com
        ui_option 5 自定义目标与SNI
        ui_nav
        ui_prompt '请选择 [1]'
        menu_choice cc "1 2 3 4 5 B" "1" || return $?
        case "$cc" in
            2) PD_OPT_VLESS_DEST="www.microsoft.com:443"; PD_OPT_VLESS_SNI="www.microsoft.com" ;;
            3) PD_OPT_VLESS_DEST="swdist.apple.com:443"; PD_OPT_VLESS_SNI="swdist.apple.com" ;;
            4) PD_OPT_VLESS_DEST="dl.google.com:443"; PD_OPT_VLESS_SNI="dl.google.com" ;;
            5) menu_field PD_OPT_VLESS_DEST '目标 host:port' "$PD_OPT_VLESS_DEST" vless_valid_dest || return $?
               menu_field PD_OPT_VLESS_SNI 'SNI，客户端使用首项' "${PD_OPT_VLESS_DEST%:*}" vless_valid_names || return $? ;;
            [Bb]) return 1 ;;
            [Qq]) info "再见 👋"; exit 0 ;;
            *) PD_OPT_VLESS_DEST="addons.mozilla.org:443"; PD_OPT_VLESS_SNI="addons.mozilla.org" ;;
        esac

        PD_OPT_VLESS_TRANSPORT="tcp"

        ui_page 'VLESS Reality / 浏览器指纹'
        ui_pair 1 Chrome 2 Firefox
        ui_pair 3 Safari 4 iOS
        ui_option 5 随机
        ui_nav
        ui_prompt '请选择 [1]'
        menu_choice fp_c "1 2 3 4 5 B" "1" || return $?
        case "$fp_c" in
            2) PD_OPT_VLESS_FP="firefox" ;;
            3) PD_OPT_VLESS_FP="safari" ;;
            4) PD_OPT_VLESS_FP="ios" ;;
            5) PD_OPT_VLESS_FP="randomized" ;;
            *) PD_OPT_VLESS_FP="chrome" ;;
        esac
        prompt_protocol_port vless || return $?
        break
    done
    run_write_locked install_protocol vless || return $?
    return 0
}

# ---- AnyTLS 配置子菜单 ----
menu_anytls_config() {
    local cc domain_input cert_c cert_path key_path legacy_sni_c
    ui_page 'AnyTLS / 服务端'
    ui_option 1 'sing-box' "$CYAN" '稳定模式（推荐）'
    printf '      %b需要域名和有效证书%b\n' "$DIM" "$RESET"
    ui_option 2 'anytls-go' "$CYAN" '快速模式，仅测试'
    ui_nav
    ui_prompt '请选择 [1]'
    menu_choice cc "1 2 B" "1" || return $?
    case "$cc" in
        2) PD_OPT_ANYTLS_BACKEND="anytls-go" ;;
        [Bb]) return 1 ;;
        [Qq]) info "再见 👋"; exit 0 ;;
        *) PD_OPT_ANYTLS_BACKEND="sing-box" ;;
    esac

    if [ "$PD_OPT_ANYTLS_BACKEND" = "sing-box" ]; then
        ui_page 'AnyTLS / 域名'
        printf '  %b每台 VPS 建议使用独立子域名\n  Cloudflare 请选择 DNS only%b\n' "$DIM" "$RESET"
        menu_field domain_input "域名" "${PD_OPT_ANYTLS_DOMAIN:-}" validate_hostname "AnyTLS 域名" || return $?
        PD_OPT_ANYTLS_DOMAIN="$domain_input"
        PD_OPT_ANYTLS_SNI="$PD_OPT_ANYTLS_DOMAIN"
        # 让配置输出默认使用该域名，而不是自动探测 IP。
        PUBLIC_HOST="$PD_OPT_ANYTLS_DOMAIN"
        PD_PUBLIC_HOST="$PD_OPT_ANYTLS_DOMAIN"

        ui_page 'AnyTLS / 证书'
        ui_option 1 自动 "$CYAN" '复用证书或用 certbot 申请'
        ui_option 2 指定已有证书路径
        ui_option 3 自签证书 "$YELLOW" 仅测试
        ui_nav
        ui_prompt '请选择 [1]'
        menu_choice cert_c "1 2 3 B" "1" || return $?
        case "$cert_c" in
            2)
                PD_OPT_ANYTLS_CERT_MODE="existing"
                menu_field cert_path "fullchain.pem 路径" "" menu_existing_file || return $?
                menu_field key_path "privkey.pem 路径" "" menu_existing_file || return $?
                PD_OPT_ANYTLS_CERT_PATH="$cert_path"
                PD_OPT_ANYTLS_KEY_PATH="$key_path" ;;
            3) PD_OPT_ANYTLS_CERT_MODE="self-signed" ;;
            *) PD_OPT_ANYTLS_CERT_MODE="auto" ;;
        esac
        PD_OPT_ANYTLS_PADDING="standard"
        PD_OPT_ANYTLS_REUSE="auto"
    else
        ui_page 'anytls-go / 客户端 SNI'
        ui_pair 1 '不写 SNI' 2 www.microsoft.com
        ui_pair 3 www.apple.com 4 cloudflare.com
        ui_nav
        ui_prompt '请选择 [1]'
        menu_choice legacy_sni_c "1 2 3 4 B" "1" || return $?
        case "$legacy_sni_c" in
            2) PD_OPT_ANYTLS_SNI="www.microsoft.com" ;;
            3) PD_OPT_ANYTLS_SNI="www.apple.com" ;;
            4) PD_OPT_ANYTLS_SNI="cloudflare.com" ;;
            *) PD_OPT_ANYTLS_SNI="" ;;
        esac
        PD_OPT_ANYTLS_CERT_MODE="self-signed"
        PD_OPT_ANYTLS_PADDING="standard"
    fi
    prompt_protocol_port anytls || return $?
    run_write_locked install_protocol anytls || return $?
    return 0
}
menu_install() {
    local cc proto
    local -a protocols=(snell hy2 vless anytls)
    ui_page '安装协议'
    ui_option 1 'Snell        ' "$CYAN" 'v4 / v5 / v6'
    ui_option 2 'Hysteria2    ' "$CYAN" 'Surge / SR'
    ui_option 3 'VLESS Reality' "$CYAN" 'TCP + Vision'
    ui_option 4 'AnyTLS       ' "$CYAN" 'Surge / SR'
    ui_nav 返回主菜单
    ui_prompt
    menu_choice cc "1 2 3 4 B" "" || return $?
    proto="${protocols[$((cc - 1))]}"
    if state_installed "$proto"; then
        info "$(pname "$proto") 已安装，请从管理协议修改配置，或从更新中心升级"
        return 0
    fi
    case "$cc" in
        1) menu_snell_config || return $? ;;
        2) menu_hy2_config || return $? ;;
        3) menu_vless_config || return $? ;;
        4) menu_anytls_config || return $? ;;
        [Bb]) return 1 ;;
        [Qq]) info "再见 👋"; exit 0 ;;
        *) warn "无效选择" ;;
    esac
    return 0
}

menu_config_output() {
    get_ip || return 1
    if [ -n "${1:-}" ]; then show_config_only "$1"; else show_config; fi
}

menu_vless_edit() {
    local VL_DEST VL_NAMES VL_FP dest names fp confirm fallback
    vless_read_profile "$(pdir vless)" || { err "无法读取当前 VLESS 配置"; return 1; }
    ui_page 'VLESS Reality / 修改配置'
    echo "  端口和认证信息保持不变。多个 SNI 用逗号分隔，客户端使用第一项。"
    menu_field dest '目标 host:port' "$VL_DEST" vless_valid_dest || return $?
    fallback="$VL_NAMES"
    [ "${dest%:*}" = "${VL_DEST%:*}" ] || fallback="${dest%:*}"
    menu_field names SNI "$fallback" vless_valid_names || return $?
    menu_field fp '指纹 chrome/firefox/safari/ios/randomized' "$VL_FP" vless_valid_fp || return $?
    if [ "$dest" != "$VL_DEST" ] || [ "$names" != "$VL_NAMES" ]; then
        warn "将替换目标和允许的 SNI 列表。运行中的 Xray 会短暂重启，失败自动尝试回滚。"
    elif [ "$fp" != "$VL_FP" ]; then
        info "只更新客户端指纹，无需重启"
    else
        info "设置未变化"; return 0
    fi
    printf '  目标 %s  SNI %s  指纹 %s\n' "$dest" "$names" "$fp"
    ui_prompt '输入 yes 确认'
    IFS= read -r confirm && [ "$confirm" = yes ] || { _PD_MENU_CANCELLED=1; return 2; }
    run_write_locked vless_reconfigure "$dest" "$names" "$fp" "$VL_DEST" "$VL_NAMES" "$VL_FP"
}

menu_protocol_manage_generic() {
    local proto="$1" cc choices="1 2 3 4 5 6 7 B"
    [ "$proto" != vless ] || choices="1 2 3 4 5 6 7 8 B"
    while true; do
        ui_page "$(pname "$proto") 管理"
        ui_pair 1 查看配置 2 升级服务端
        ui_pair 3 重启服务 4 停止服务 "$YELLOW"
        ui_pair 5 启动服务 6 查看日志
        ui_option 7 卸载协议 "$RED"
        [ "$proto" != vless ] || ui_option 8 '修改目标、SNI 和指纹' "$CYAN"
        ui_nav
        ui_prompt
        menu_choice cc "$choices" "" || return $?
        case "$cc" in
            1) menu_action menu_config_output "$proto" ;;
            2) menu_action menu_confirm_update "$proto" ;;
            3) menu_action run_write_locked restart_service "$proto" ;;
            4) menu_action run_write_locked stop_service "$proto" ;;
            5) menu_action run_write_locked start_service "$proto" ;;
            6) menu_action show_log "$proto" ;;
            7) menu_action run_write_locked uninstall_protocol "$proto"; return 1 ;;
            8) menu_action menu_vless_edit ;;
            [Bb]) return 1 ;;
            [Qq]) info "再见 👋"; exit 0 ;;
            *) warn "无效选择" ;;
        esac
    done
}

snell_show_mode() {
    case "${1-$(snell_current_mode)}" in
        default) echo "  模式 default（加密、流量整形）" ;;
        unshaped) echo "  模式 unshaped（加密、无流量整形）" ;;
        unsafe-raw) warn "模式 unsafe-raw（Snell 未加密）" ;;
        *) echo "  模式未明确配置" ;;
    esac
}

menu_snell_direct_mode() {
    local current="$1" choice target confirm
    ui_page 'Snell v6 直连模式'
    printf '  当前模式  %b%s%b\n\n' "$BOLD" "$current" "$RESET"
    ui_option 1 'default ' "$CYAN" '加密和流量整形（推荐）'
    ui_option 2 unshaped "$CYAN" '加密，关闭流量整形'
    ui_nav
    ui_prompt
    menu_choice choice "1 2 B" "" || return $?
    case "$choice" in 1) target=default ;; 2) target=unshaped ;; *) return 2 ;; esac
    if [ "$current" = "$target" ]; then info "当前已是 ${target}，无需重启"; return 0; fi
    warn "$current → $target 将只重启 Snell，连接会短暂中断。启动或监听检查失败时自动尝试回滚。"
    echo "  请保留独立的管理连接。成功后，所有客户端需同步改为 ${target}，保持 ShadowTLS 关闭。"
    printf '  确认切换？输入 yes 继续，默认取消: '
    IFS= read -r confirm && [ "$confirm" = yes ] || { _PD_MENU_CANCELLED=1; return 2; }
    run_write_locked snell_switch_direct_mode "$current" "$target"
}

menu_snell_manage() {
    local cc confirm major version port sts mode choices
    while true; do
        major=$(snell_installed_major 2>/dev/null || echo "?")
        version=$(state_get snell version 2>/dev/null || true)
        port=$(state_get snell port 2>/dev/null || true)
        sts="未启用"; [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && sts="已启用"
        ui_page "Snell v${major} 管理"
        printf '  %b%s%b  /  端口 %s\n' "$BOLD" "${version:-未知}" "$RESET" "${port:-未知}"
        printf '  ShadowTLS  %s\n' "$sts"
        mode=""
        if [ "$major" = 6 ]; then
            mode=$(snell_current_mode)
            snell_show_mode "$mode"
        fi
        ui_section '配置与服务'
        ui_pair 1 查看状态与配置 2 '输出 Surge 配置'
        ui_pair 3 '启用 ShadowTLS' 4 '修改 ShadowTLS'
        ui_pair 5 '关闭 ShadowTLS' 6 '升级服务端（当前大版本）'
        ui_pair 7 重启服务 8 '停止 / 启动' "$YELLOW"
        ui_pair 9 查看日志 10 '卸载 Snell' "$RED"
        choices="1 2 3 4 5 6 7 8 9 10 B"
        if [ "$mode" = unsafe-raw ] && [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
            ui_option 11 '启用 Snell 加密' "$CYAN" '转为 unshaped'
            choices+=" 11"
        elif [[ "$mode" = default || "$mode" = unshaped ]] && [ "$sts" = 未启用 ] &&
            [ "$(state_get snell shadowtls_enabled)" = 0 ]; then
            ui_option 11 'Snell v6 直连模式管理'
            choices+=" 11"
        fi
        ui_nav
        ui_prompt
        menu_choice cc "$choices" "" || return $?
        case "$cc" in
            1) show_status; menu_action menu_config_output snell ;;
            2) menu_action menu_config_output snell ;;
            3) menu_prompt_shadowtls_options 0 || return $?; menu_action run_write_locked snell_enable_shadowtls ;;
            4) menu_prompt_shadowtls_options 1 || return $?; menu_action run_write_locked snell_reconfigure_shadowtls ;;
            5)
                echo -ne "  确认关闭ShadowTLS并恢复普通Snell？输入yes: "; read -r confirm
                if [ "$confirm" = yes ]; then menu_action run_write_locked snell_disable_shadowtls; else info "已取消"; fi ;;
            6) menu_action menu_confirm_update snell ;;
            7) menu_action run_write_locked restart_service snell ;;
            8)
                if systemctl is-active --quiet snell 2>/dev/null; then
                    menu_action run_write_locked stop_service snell
                else
                    menu_action run_write_locked start_service snell
                fi ;;
            9) menu_action show_log snell ;;
            10) menu_action run_write_locked uninstall_protocol snell; return 1 ;;
            11)
                if [ "$mode" != unsafe-raw ]; then
                    menu_action menu_snell_direct_mode "$mode"
                    continue
                fi
                warn "将重启 Snell 和 ShadowTLS，现有连接会中断。服务或监听检查失败时自动尝试回滚。"
                echo "  成功后，所有客户端都要改为 unshaped 才能重新连接，请准备好独立的管理通道。"
                printf '  确认迁移？输入 yes 继续，默认取消: '
                if IFS= read -r confirm && [ "$confirm" = yes ]; then
                    menu_action run_write_locked snell_migrate_shadowtls_mode
                else
                    info "已取消"
                fi ;;
            [Bb]) return 1 ;;
            [Qq]) info "再见 👋"; exit 0 ;;
            *) warn "无效选择" ;;
        esac
    done
}

menu_manage() {
    local cc proto status name major
    ui_page '协议管理'
    local i=0
    local -a protocols=()
    for proto in $ALL_PROTOS; do
        protocols+=("$proto"); i=$((i + 1)); name=$(pname "$proto")
        if state_installed "$(pkey "$proto")"; then
            status="${GREEN}已安装${RESET}"
            if [ "$proto" = snell ]; then
                major=$(snell_installed_major 2>/dev/null || echo "?")
                name="Snell v${major}"
                [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ] && name+=" + ShadowTLS"
            fi
        else
            status="${DIM}未安装${RESET}"
        fi
        printf '  %b[%s]%b %-21s  %b\n' "$CYAN" "$i" "$RESET" "$name" "$status"
    done
    echo
    ui_pair A 查看全部配置 E 导出配置
    ui_nav 返回主菜单
    ui_prompt
    menu_choice cc "1 2 3 4 A a E e B" "" || return $?
    case "$cc" in
        [1-4])
            proto="${protocols[$((cc - 1))]}"
            state_installed "$(pkey "$proto")" || { warn "$(pname "$proto")未安装，请先从安装协议进入"; return 0; }
            if [ "$proto" = snell ]; then
                menu_snell_manage || true
            else
                menu_protocol_manage_generic "$proto" || true
            fi ;;
        [Aa]) menu_action menu_config_output ;;
        [Ee]) menu_action run_write_locked run_export ;;
        [Bb]) return 1 ;;
        [Qq]) info "再见 👋"; exit 0 ;;
        *) warn "无效选择" ;;
    esac
    return 0
}

menu_view() {
    echo -e "  ${MAGENTA}查看配置${RESET}"
    echo -e "  [1] 单协议配置行                    "
    echo -e "  [2] 全部协议配置                    "
    echo -e "  [3] 导出配置文件                    "
    echo -e "  [B] ${DIM}返回主菜单${RESET}                     "
    echo ""
    echo -ne "  选择: "
    menu_choice cc "1 2 3 B" "" || return $?
    case "$cc" in
        1) menu_action pick_proto "配置" menu_config_output ;;
        2) menu_action menu_config_output ;;
        3) menu_action run_write_locked run_export ;;
        [Bb]) return 1 ;;
        [Qq]) info "再见 👋"; exit 0 ;;
        *) warn "无效选择" ;;
    esac
    return 0
}

forward_show_rules() {
    local rules id enabled proto listen target dest name family line status traffic bytes index=0
    rules=$(forward_rules_file)
    PF_LINES=()
    ui_page '端口转发'
    status=$(forward_runtime_status || true)
    printf '  运行状态  %b%s%b\n' "$BOLD" "$status" "$RESET"
    if [ ! -s "$rules" ]; then echo '  暂无端口转发'; return 0; fi
    traffic=$(forward_traffic)
    while IFS= read -r line; do
        IFS='|' read -r id enabled proto listen target dest name family <<< "$line"
        index=$((index+1)); PF_LINES[$index]="$line"
        status="已停用"; [ "$enabled" != 1 ] || status="已启用"
        case "${family:-4}" in 4) family=IPv4 ;; 6) family=IPv6 ;; dual) family=双栈 ;; esac
        case "$proto" in tcp) proto=TCP ;; udp) proto=UDP ;; both) proto=TCP+UDP ;; esac
        bytes=$(awk -v key="$id" '$1==key {v=$2; i=1; split("B KiB MiB GiB TiB",u); while(v>=1024 && i<5){v/=1024;i++} printf "%.1f %s",v,u[i]}' <<< "$traffic")
        [[ "$target" != *:* ]] || target="[$target]"
        printf '  [%d] %s   %s  %s  %s\n      :%s → %s:%s   %s\n' "$index" "$name" "$family" "$proto" "$status" "$listen" "$target" "$dest" "${bytes:-—}"
    done < "$rules"
    echo '  流量为双向合计，规则重建或重启后清零。'
}

menu_forward_target_port() { forward_port_pair "$PF_LISTEN" "$1"; }

menu_forward_prompt_fields() {
    local pc af
    menu_field PF_NAME "名称" "${1:-}" forward_validate_name || return $?
    echo '  协议: [1] TCP  [2] UDP  [3] TCP+UDP'
    case "${2:-tcp}" in tcp) pc=1 ;; udp) pc=2 ;; both) pc=3 ;; esac
    printf '  选择 [%s]: ' "$pc"
    menu_choice pc "1 2 3 B" "$pc" || return $?
    case "$pc" in 1) PF_PROTO=tcp ;; 2) PF_PROTO=udp ;; 3) PF_PROTO=both ;; esac
    menu_field PF_LISTEN "入口端口或范围" "${3:-}" forward_ports || return $?
    menu_field PF_TARGET "目标 IPv4 / IPv6 / 域名" "${4:-}" forward_validate_host || return $?
    if forward_is_domain "$PF_TARGET"; then
        af="${6:-4}"; [ "$af" != dual ] || af=3
        ui_prompt "解析与入口 [4] IPv4  [6] IPv6  [3] 双栈，默认 $af"
        menu_choice af "4 6 3 B" "$af" || return $?
        PF_FAMILY="$af"; [ "$af" != 3 ] || PF_FAMILY=dual
    elif [[ "$PF_TARGET" = *:* ]]; then PF_FAMILY=6
    else PF_FAMILY=4; fi
    menu_field PF_TARGET_PORT "目标端口或等长范围" "${5:-}" menu_forward_target_port || return $?
}

menu_forward_edit() {
    local line="${1:-}" id="" enabled proto listen target dest name family confirm action=add
    if [ -n "$line" ]; then
        IFS='|' read -r id enabled proto listen target dest name family <<< "$line"
        action=modify
        menu_forward_prompt_fields "$name" "$proto" "$listen" "$target" "$dest" "$family" || return $?
    else
        menu_forward_prompt_fields || return $?
    fi
    printf '  %s  %s  :%s → %s  目标端口 %s  地址族 %s\n' "$PF_NAME" "$PF_PROTO" "$PF_LISTEN" "$PF_TARGET" "$PF_TARGET_PORT" "$PF_FAMILY"
    if [ "$PF_FAMILY" != 4 ]; then warn "启用 IPv6 转发可能影响依赖路由器通告的网络，请先核对路由。"; fi
    ui_prompt '输入 yes 确认'
    read -r confirm || confirm=""
    [ "$confirm" = yes ] || { _PD_MENU_CANCELLED=1; return 2; }
    run_write_locked forward_change "$action" "$id" "$line" "$PF_NAME" "$PF_PROTO" "$PF_LISTEN" "$PF_TARGET" "$PF_TARGET_PORT" "$PF_FAMILY"
}

forward_probe() {
    local key="$1" id af proto listen addr dest host ok=0 failed=0
    forward_check_live "$(forward_dir)" || { warn "请先检查并修复规则"; return 1; }
    while IFS='|' read -r id af proto listen addr dest host; do
        [ "$id" = "$key" ] || continue
        if [ "$proto" = udp ]; then warn "IPv$af UDP 请使用真实客户端验证"; continue; fi
        ok=1
        if timeout 4 bash -c 'exec 3<>"/dev/tcp/$1/$2"' pd-tcp "$addr" "${dest%-*}" 2>/dev/null; then
            info "IPv$af 目标 TCP 首端口可连接"
        else err "IPv$af 目标 TCP 首端口连接失败"; failed=1; fi
    done < "$(forward_dir)/active"
    [ "$ok" != 0 ] || info "没有已启用的 TCP 目标"
    echo '  此检查不验证入口、整个端口段或代理握手。'
    return "$failed"
}

menu_forward_rule() {
    local line="$1" id enabled proto listen target dest name family op confirm label=启用
    IFS='|' read -r id enabled proto listen target dest name family <<< "$line"
    [ "$enabled" != 1 ] || label=停用
    ui_page "$name · $id"
    printf '  %s  :%s → %s  目标端口 %s\n' "$proto" "$listen" "$target" "$dest"
    if [ -f "$(forward_dir)/active" ]; then
        awk -F'|' -v id="$id" '$1==id && !seen[$2]++ {print "  IPv"$2"  " $5}' "$(forward_dir)/active"
    fi
    ui_pair 1 修改 2 "$label"
    ui_pair 3 删除 4 '测试目标 TCP 首端口'
    ui_nav; ui_prompt
    menu_choice op "1 2 3 4 B" || return $?
    case "$op" in
        1) menu_forward_edit "$line" ;;
        2) run_write_locked forward_change toggle "$id" "$line" ;;
        3)
            ui_prompt "删除 $id？输入 yes"
            read -r confirm || confirm=""
            [ "$confirm" = yes ] || { _PD_MENU_CANCELLED=1; return 2; }
            run_write_locked forward_change delete "$id" "$line" ;;
        4) forward_probe "$id" ;;
    esac
}

menu_forwarding() {
    local cc
    local -a PF_LINES
    while true; do
        forward_show_rules
        ui_section '输入序号管理规则'
        ui_pair A 添加转发 R '检查并修复 / 刷新域名'
        ui_nav 返回主菜单; ui_prompt
        IFS= read -r cc || return 2
        case "$cc" in
            a|A) menu_action menu_forward_edit ;;
            r|R) menu_action run_write_locked forward_change repair "" ;;
            b|B) return 0 ;;
            q|Q) info "已退出"; exit 0 ;;
            *)
                if [[ "$cc" =~ ^[1-9][0-9]{0,2}$ ]] && [ -n "${PF_LINES[$cc]:-}" ]; then
                    menu_action menu_forward_rule "${PF_LINES[$cc]}"
                else warn "请选择有效的规则序号"; fi ;;
        esac
    done
}

menu_system() {
    local cc
    ui_page '诊断与系统工具'
    ui_option 1 只读诊断
    ui_option 2 'BBR 优化'
    ui_option 3 '安装 / 升级 BBRv3 内核' "$YELLOW"
    ui_option 4 卸载全部协议 "$RED"
    ui_nav 返回主菜单
    ui_prompt
    menu_choice cc "1 2 3 4 B" || return $?
    case "$cc" in
        1) menu_action doctor_run 0 ;;
        2) menu_action run_write_locked enable_bbr ;;
        3) menu_action run_write_locked enable_bbrv3_kernel ;;
        4) menu_action run_write_locked remove_all ;;
    esac
}


menu_confirm_update() {
    local component="$1" offer="${2:-}" current target channel name answer
    if [ -z "$offer" ]; then
        _PD_VERSION_QUERY=1 inspect_update "$component" || { err "${UPDATE_NAME}：${UPDATE_HINT}"; return 1; }
        if [ "$UPDATE_STATUS" != newer ]; then display_update; return 0; fi
        offer="$UPDATE_CURRENT|$UPDATE_TARGET|$UPDATE_CHANNEL|$UPDATE_NAME"
    fi
    IFS='|' read -r current target channel name <<< "$offer"
    ui_page "更新 $name"
    printf '  当前 v%s → 目标 v%s（%s）\n' "${current#v}" "${target#v}" "$channel"
    if [ "$component" = manager ]; then
        echo '  只替换管理脚本，代理服务继续运行。'
    else
        echo '  保留端口、配置和凭据。切换失败将尝试自动回滚。'
        case "$component" in
            snell)
                if [ -f "$SYSTEMD_DIR/shadowtls-snell.service" ]; then
                    echo '  Snell 与前置 ShadowTLS 会短暂中断，只替换 Snell 程序。'
                else
                    echo '  Snell 会短暂中断。'
                fi ;;
            shadowtls) echo '  只切换 ShadowTLS，前端连接会中断。需要 Snell 正在运行。' ;;
            hy2) echo '  Hysteria2 会短暂中断，已启用的跳跃规则会重新加载。' ;;
            *) printf '  %s 会短暂中断。\n' "$name" ;;
        esac
    fi
    printf '  确认更新？[y/N] '
    menu_choice answer "y Y n N B" N || return $?
    case "$answer" in y|Y) ;; *) _PD_MENU_CANCELLED=1; return 2 ;; esac
    if [ "$component" = manager ]; then
        PD_UPDATE=1 PD_EXPECTED_MANAGER_VERSION="$target" run_write_locked self_install || return $?
        info "请重新运行 sudo pd 打开新版菜单"
        exit 0
    fi
    run_write_locked upgrade_protocol "$component" "$offer"
}

menu_update_center() {
    local cc refresh=1
    local -a update_choices=() update_offers=() update_rows=()
    while true; do
        if [ "$refresh" = 1 ]; then
            check_updates menu || warn "部分查询失败，其他组件仍可更新"
            refresh=0
        else
            ui_page '更新中心 / 上次检查'
            printf '%s\n' "${update_rows[@]}"
        fi
        ui_section '最近更新'
        show_update_history 1 panel
        echo
        ui_pair 1 重新检查 H 更新历史
        ui_nav
        ui_prompt '请选择编号，更新前会再次确认'
        menu_choice cc "1 2 3 4 5 6 7 h H B" || return $?
        case "$cc" in
            1) refresh=1 ;;
            H|h) ui_page '最近 50 次成功更新'; show_update_history 50 panel; menu_pause ;;
            *)
                if [ -n "${update_offers[$cc]:-}" ]; then
                    menu_action menu_confirm_update "${update_choices[$cc]}" "${update_offers[$cc]}"
                    [ "${_PD_MENU_CANCELLED:-0}" = 1 ] || refresh=1
                else
                    warn "该编号没有可执行的更新"
                fi ;;
        esac
    done
}

menu_main() {
    local cc
    while true; do
        show_status panel
        ui_section '常用操作'
        ui_pair 1 安装协议 2 管理协议
        ui_pair 3 端口转发 4 诊断与系统工具
        ui_pair 5 更新中心 Q 退出 "$DIM"
        ui_prompt
        menu_choice cc "1 2 3 4 5" || break
        case "$cc" in
            1) menu_action menu_install ;;
            2) while menu_manage; do :; done ;;
            3) menu_forwarding || true ;;
            4) while menu_system; do :; done ;;
            5) menu_update_center || true ;;
        esac
    done
}

# 注册协议表
register_protocols

# 回归测试只加载定义，不执行 CLI、root 检查或菜单。
if [ "${PD_TEST_MODE:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi

# ============================================================
# CLI 派发（统一入口 — 协议名归一化一处完成）
# ============================================================

# 写操作需要 root，读操作不需要

validate_cli_arity() {
    local action="${1:-}"
    case "$action" in
        --install|-i|--uninstall|-r|--upgrade|-u|--restart|--stop|--start|--log|-l|--config|-c)
            [ "$#" -eq 2 ] || cli_usage_error "$action 需要且只接受一个协议参数" ;;
        --config-all|--show|--status|-s|--export|--forward-refresh|--bbr|--bbrv3|--check-update|--update|--self-test)
            [ "$#" -eq 1 ] || cli_usage_error "$action 不接受额外参数" ;;
        --doctor)
            [ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "${2:-}" = --json ]; } \
                || cli_usage_error "--doctor 仅接受可选的 --json" ;;
        --remove-all)
            [ "$#" -eq 1 ] || { [ "$#" -eq 2 ] && [ "${2:-}" = --yes ]; } \
                || cli_usage_error "--remove-all 仅接受可选的 --yes" ;;
        "") [ "$#" -eq 0 ] || cli_usage_error "意外参数" ;;
        *) cli_usage_error "未知参数: $action" ;;
    esac
}

validate_cli_arity "$@"

# 一行式协议派发：resolve_proto 归一化 → 调用目标函数
cli_dispatch() {
    local action="$1" proto="${2:-}"
    case "$action" in
        install)
            [ -z "$proto" ] && die "用法: pd --install <snell|hy2|vless|anytls>"
            check_root; detect_os; detect_arch; get_mem
            run_write_locked self_install || warn "pd 更新失败，使用缓存版本"
            proto=$(resolve_proto "$proto") || die "未知协议: $proto，可选: snell hy2 vless anytls"
            # CLI 路径：无环境变量时重置为默认值，防止交互菜单污染
            [ -z "${PD_SNELL_MODE:-}" ] && PD_OPT_SNELL_MODE="standard"
            [ -z "${PD_HY2_HOP:-}" ] && PD_OPT_HY2_HOP=0
            [ -z "${PD_HY2_HOP_RANGE:-}" ] && PD_OPT_HY2_HOP_RANGE=""
            [ -z "${PD_VLESS_DEST:-}" ] && PD_OPT_VLESS_DEST="addons.mozilla.org:443"
            [ -z "${PD_VLESS_SNI:-}" ] && PD_OPT_VLESS_SNI="${PD_OPT_VLESS_DEST%:*}"
            [ -z "${PD_VLESS_TRANSPORT:-}" ] && PD_OPT_VLESS_TRANSPORT="tcp"
            [ -z "${PD_VLESS_FP:-}" ] && PD_OPT_VLESS_FP="chrome"
            [ -z "${PD_ANYTLS_BACKEND:-}" ] && PD_OPT_ANYTLS_BACKEND="sing-box"
            [ -z "${PD_ANYTLS_DOMAIN:-}" ] && PD_OPT_ANYTLS_DOMAIN="${PD_PUBLIC_HOST:-}"
            [ -z "${PD_ANYTLS_CERT_MODE:-}" ] && PD_OPT_ANYTLS_CERT_MODE="auto"
            [ -z "${PD_ANYTLS_PADDING:-}" ] && PD_OPT_ANYTLS_PADDING="standard"
            [ -z "${PD_ANYTLS_SNI:-}" ] && PD_OPT_ANYTLS_SNI="${PD_OPT_ANYTLS_DOMAIN:-}"
            [ -z "${PD_ANYTLS_REUSE:-}" ] && PD_OPT_ANYTLS_REUSE="auto"
            run_write_locked install_protocol "$proto" ;;
        uninstall)
            [ -z "$proto" ] && die "用法: pd --uninstall <snell|hy2|vless|anytls>"
            check_root; detect_os
            proto=$(resolve_proto "$proto") || die "未知协议: $proto"
            run_write_locked uninstall_protocol "$proto" ;;
        upgrade)
            check_root; detect_os; detect_arch
            if [ "$proto" != shadowtls ]; then
                proto=$(resolve_proto "$proto") || die "升级组件应为 snell、shadowtls、hy2、vless 或 anytls"
            fi
            run_write_locked upgrade_protocol "$proto" ;;
        restart)
            [ -z "$proto" ] && die "用法: pd --restart <snell|hy2|vless|anytls>"
            check_root
            proto=$(resolve_proto "$proto") || die "未知协议: $proto"
            run_write_locked restart_service "$proto" ;;
        stop)
            [ -z "$proto" ] && die "用法: pd --stop <snell|hy2|vless|anytls>"
            check_root
            proto=$(resolve_proto "$proto") || die "未知协议: $proto"
            run_write_locked stop_service "$proto" ;;
        start)
            [ -z "$proto" ] && die "用法: pd --start <snell|hy2|vless|anytls>"
            check_root
            proto=$(resolve_proto "$proto") || die "未知协议: $proto"
            run_write_locked start_service "$proto" ;;
        log)
            [ -z "$proto" ] && die "用法: pd --log <snell|hy2|vless|anytls>"
            proto=$(resolve_proto "$proto") || die "未知协议: $proto"
            show_log "$proto" ;;
        config)
            [ -z "$proto" ] && die "用法: pd --config <snell|hy2|vless|anytls>"
            check_root; detect_os; detect_arch; get_ip
            proto=$(resolve_proto "$proto") || die "未知协议: $proto"
            show_config_only "$proto" ;;
    esac
}

case "${1:-}" in
    --self-test)   pd_static_self_test; exit $? ;;
    --install|-i)  cli_dispatch install  "${2:-}" ; exit $? ;;
    --uninstall|-r)
        case "${2:-}" in
            all|--all) check_root; run_write_locked remove_all; exit $? ;;
        esac
        cli_dispatch uninstall "${2:-}" ; exit $? ;;
    --upgrade|-u)  cli_dispatch upgrade  "${2:-}" ; exit $? ;;
    --restart)     cli_dispatch restart  "${2:-}" ; exit $? ;;
    --stop)        cli_dispatch stop     "${2:-}" ; exit $? ;;
    --start)       cli_dispatch start    "${2:-}" ; exit $? ;;
    --log|-l)      cli_dispatch log      "${2:-}" ; exit $? ;;
    --config|-c)   cli_dispatch config   "${2:-}" ; exit $? ;;
    --config-all)
        check_root; detect_os; detect_arch; get_ip
        for p in $ALL_PROTOS; do
            state_installed "$(pkey "$p")" || continue
            echo "=== $(pname "$p") ==="
            show_config_only "$p"
            echo ""
        done
        exit 0 ;;
    --show)
        check_root; detect_os; detect_arch; get_ip; get_mem; show_config; exit 0 ;;
    --status|-s)
        detect_os; detect_arch; get_mem; show_status; exit 0 ;;
    --doctor)
        if [ "${2:-}" = --json ]; then doctor_run 1; else doctor_run 0; fi
        exit $? ;;
    --forward-refresh)
        check_root; run_write_locked forward_change refresh ""; exit $? ;;
    --export)
        check_root; run_write_locked run_export; exit $? ;;
    --bbr)
        check_root; detect_os; run_write_locked enable_bbr; exit $? ;;
    --bbrv3)
        check_root; detect_os; detect_arch; run_write_locked enable_bbrv3_kernel; exit $? ;;
    --check-update)
        detect_arch; check_updates; exit $? ;;
    --update)
        check_root; PD_UPDATE=1 run_write_locked self_install; exit $? ;;
    --remove-all)
        check_root; [ "${2:-}" = "--yes" ] && PD_YES=1; run_write_locked remove_all; exit $? ;;
esac

# ============================================================
# 主菜单循环
# ============================================================

check_root
detect_os; detect_arch; get_mem
run_write_locked self_install || warn "pd 更新失败，使用缓存版本"

menu_main
