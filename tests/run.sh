#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/pd-tests-XXXXXX")
export TMPDIR="$TEST_ROOT"
TEST_SCRIPT="$ROOT/install.sh"
# macOS /bin/bash 3.2 不能声明关联数组；测试只触达与注册表无关或已覆写
# 的函数，因此生成一个仅供加载函数定义的兼容副本。生产脚本仍严格要求 Bash 4+。
if [ "${BASH_VERSINFO[0]:-0}" -lt 4 ]; then
    TEST_SCRIPT="$TEST_ROOT/install-bash3-compat.sh"
    sed -e 's/^declare -A PROTO=()/declare -a PROTO=()/' \
        -e 's/^declare -a _PD_TMPFILES=()/declare -a _PD_TMPFILES=("")/' \
        -e 's/^\[ "${BASH_VERSINFO.*$/true # Bash 3 test compatibility/' \
        -e 's/^register_protocols$/: # registry not needed by portable tests/' \
        "$ROOT/install.sh" > "$TEST_SCRIPT"
    chmod +x "$TEST_SCRIPT"
fi
export PD_TEST_MODE=1
export PD_BASE_DIR="$TEST_ROOT/pd"
export PD_STATE_FILE="$PD_BASE_DIR/state"
export PD_SYSTEMD_DIR="$TEST_ROOT/systemd"
export PD_INSTALLED_BIN="$TEST_ROOT/bin/pd"
export PD_LOCK_FILE="$TEST_ROOT/run/lock/pd-proxy.lock"
mkdir -p "$PD_BASE_DIR" "$PD_SYSTEMD_DIR" "$TEST_ROOT/bin"

# 让文本断言在终端直接运行和重定向运行时保持一致。
export NO_COLOR=1
# shellcheck source=../install.sh
source "$TEST_SCRIPT"
[ "${BASH_VERSINFO[0]:-0}" -ge 4 ] || _PD_TMPFILES+=("")
test_cleanup() {
    local rc=$?
    set +e
    cleanup_tmpfiles
    rm -rf "$TEST_ROOT"
    exit "$rc"
}
trap test_cleanup EXIT

passes=0
failures=0

pass() { echo "ok - $1"; passes=$((passes + 1)); }
fail() { echo "not ok - $1" >&2; failures=$((failures + 1)); }
run_test_subshell() {
    local fn="$1"
    (
        set -e
        "$fn"
    )
}
run_test() {
    local name="$1" fn="$2" rc had_errexit=0
    [[ $- == *e* ]] && had_errexit=1
    set +e
    run_test_subshell "$fn"
    rc=$?
    [ "$had_errexit" -eq 0 ] || set -e
    if [ "$rc" -eq 0 ]; then pass "$name"; else fail "$name"; fi
}

test_framework_errexit_self_check() {
    framework_false_then_true() {
        false
        true
    }
    local rc
    set +e
    run_test_subshell framework_false_then_true
    rc=$?
    set -e
    [ "$rc" -ne 0 ]
}

test_transaction_control_flow() {
    local marker="$TEST_ROOT/rollback-called"
    transaction_rollback() { printf rollback > "$marker"; _PD_TXN_DIR=""; _PD_TXN_PROTO=""; return 0; }
    transaction_commit() { return 99; }
    fails_with_die() { die "intentional transaction failure"; }
    _PD_TXN_DIR="$TEST_ROOT/fake-txn"
    _PD_TXN_PROTO=vless
    set +e
    transaction_run fails_with_die >/dev/null 2>&1
    local rc=$?
    set -e
    [ "$rc" -ne 0 ]
    [ -f "$marker" ]
}

test_no_err_rollback_trap() {
    [ -z "$(trap -p ERR)" ]
}

test_mktemp_tracking() {
    local before=${#_PD_TMPFILES[@]} temp_file
    mktemp_pd temp_file
    [ -f "$temp_file" ]
    [ "${#_PD_TMPFILES[@]}" -eq $((before + 1)) ]
}

test_transaction_tmpfiles_are_scoped_and_cleaned() {
    local tmp_root="$TEST_ROOT/transaction-tmp" snapshot rc
    mkdir -p "$tmp_root"
    TMPDIR="$tmp_root"
    export TMPDIR

    txn_make_success() {
        local f d
        mktemp_pd f
        mktemp_dir_pd d
        [ -f "$f" ]
        [ -d "$d" ]
    }
    txn_make_failure() {
        local f d
        mktemp_pd f
        mktemp_dir_pd d
        [ -f "$f" ]
        [ -d "$d" ]
        return 23
    }
    transaction_commit() {
        [ -d "$_PD_TXN_DIR" ] || return 1
        rm -rf -- "$_PD_TXN_DIR"
        _PD_TXN_DIR=""; _PD_TXN_PROTO=""
    }
    transaction_rollback() {
        [ -d "$_PD_TXN_DIR" ] || return 1
        rm -rf -- "$_PD_TXN_DIR"
        _PD_TXN_DIR=""; _PD_TXN_PROTO=""
    }

    mktemp_dir_pd snapshot
    _PD_TXN_DIR="$snapshot"; _PD_TXN_PROTO=vless
    transaction_run txn_make_success
    if find "$tmp_root" -maxdepth 1 \( -name 'pd-*' -o -name 'pd-dir-*' \) -print -quit | grep -q .; then
        return 1
    fi

    mktemp_dir_pd snapshot
    _PD_TXN_DIR="$snapshot"; _PD_TXN_PROTO=vless
    set +e
    transaction_run txn_make_failure
    rc=$?
    set -e
    [ "$rc" -eq 23 ]
    if find "$tmp_root" -maxdepth 1 \( -name 'pd-*' -o -name 'pd-dir-*' \) -print -quit | grep -q .; then
        return 1
    fi
}

test_extract_zip_binary_cleans_all_paths() {
    local tmp_root="$TEST_ROOT/extract-tmp" archive="$TEST_ROOT/fake.zip" target="$TEST_ROOT/extracted" rc
    mkdir -p "$tmp_root"
    : > "$archive"
    TMPDIR="$tmp_root"
    export TMPDIR
    TEST_UNZIP_FAIL=1
    unzip() {
        if [ "${1:-}" = -Z1 ]; then
            echo demo-bin
            return 0
        fi
        [ "$TEST_UNZIP_FAIL" = 0 ] || return 1
        local dest="${4:-}"
        printf binary > "$dest/demo-bin"
    }
    set +e
    extract_zip_binary "$archive" demo-bin "$target" demo
    rc=$?
    set -e
    [ "$rc" -ne 0 ]
    if find "$tmp_root" -maxdepth 1 -name 'pd-dir-*' -print -quit | grep -q .; then return 1; fi

    TEST_UNZIP_FAIL=0
    extract_zip_binary "$archive" demo-bin "$target" demo
    [ -x "$target" ]
    if find "$tmp_root" -maxdepth 1 -name 'pd-dir-*' -print -quit | grep -q .; then return 1; fi
}

test_stage_protocol_binaries() {
    local root="$TEST_ROOT/stage" proto asset expected target
    local TMPDIR="$root/tmp" ARCH=arm64
    mkdir -p "$TMPDIR"
    printf original > "$root/live"
    pbin() { echo "$root/live"; }
    pdir() { echo "$root/installed"; }
    state_set() { : > "$root/unexpected"; return 1; }
    systemctl() { : > "$root/unexpected"; return 1; }
    download_https() {
        printf '%s\n' "${1##*/}" > "$root/asset"
        printf '\177ELFraw' > "$2"
    }
    stat() { echo 5000001; }
    extract_zip_binary() { printf '\177ELF%s' "$2" > "$3"; chmod 755 "$3"; }
    while read -r proto asset expected; do
        target="$root/$proto"
        stage_protocol_binary "$proto" v6.1.0 "$target" >/dev/null
        [ "$(cat "$root/asset")" = "$asset" ]
        [ -x "$target" ]
        [ "$(cat "$target")" = "$(printf '\177ELF%s' "$expected")" ]
    done <<'ASSETS'
snell snell-server-v6.1.0-linux-aarch64.zip snell-server
hy2 hysteria-linux-arm64 raw
vless Xray-linux-arm64-v8a.zip xray
shadowtls shadow-tls-aarch64-unknown-linux-musl raw
ASSETS
    [ ! -e "$root/installed" ] && [ ! -e "$root/unexpected" ] || return 1
    [ "$(cat "$root/live")" = original ]
    [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
}

test_stage_protocol_failure_isolated() {
    local root="$TEST_ROOT/stage-fail" ARCH=amd64
    local TMPDIR="$root/tmp"
    mkdir -p "$TMPDIR"
    printf original > "$root/live"
    download_https() { printf invalid > "$2"; }
    if stage_protocol_binary hy2 v1.0.0 "$root/new" >/dev/null 2>&1; then return 1; fi
    if stage_protocol_binary shadowtls v1.0.0 "$root/live" >/dev/null 2>&1; then return 1; fi
    download_https() { return 1; }
    if stage_protocol_binary snell v6.0.0 "$root/new" >/dev/null 2>&1; then return 1; fi
    [ ! -e "$root/new" ]
    [ "$(cat "$root/live")" = original ]
    [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
}

test_hy2_update_source() {
    local _PD_VERSION_QUERY=1 output
    pname() { echo Hysteria2; }
    pkey() { echo "$1"; }
    state_installed() { return 0; }
    state_get() { [ "$2" = version ] && echo v2.9.0; }
    curl_https() {
        [ "${!#}" = https://api.github.com/repos/HyNetworks/hysteria/releases/latest ] || return 1
        case " $* " in
            *" -fsSL "*|*" --location "*) printf '{"tag_name": "app/v2.14.1"}\n' ;;
            *) printf '{"message":"Moved Permanently"}\n' ;;
        esac
    }
    inspect_update hy2
    [ "$UPDATE_STATUS" = newer ]
    [ "$UPDATE_TARGET" = v2.14.1 ]
    output=$(display_update)
    grep -Fq 'Hysteria2  v2.9.0 → v2.14.1' <<< "$output"
    curl_https() { printf '{"message":"Moved Permanently"}\n'; }
    if inspect_update hy2 2>/dev/null; then return 1; fi
    [ -z "$UPDATE_TARGET" ] && [[ "$UPDATE_HINT" = *"发布标签"* ]] || return 1
    curl_https() { return 22; }
    if inspect_update hy2 2>/dev/null; then return 1; fi
    [ -z "$UPDATE_TARGET" ] && [[ "$UPDATE_HINT" = *"GitHub API"* ]] || return 1
}

test_hy2_bad_release_responses() {
    local body result rc
    curl_https() { printf '%s\n' "$body"; }
    for body in '{"message":"Moved Permanently"}' '{"tag_name":"core/v2.9.0"}' \
        '{"tag_name":"app/v3.0.0"}' '{"tag_name":"app/v2.9.0/other"}' '<html>error</html>'; do
        rc=0
        result=$(hy2_get_version 2>/dev/null) || rc=$?
        [ "$rc" = 2 ] && [ -z "$result" ] || return 1
    done
    # A failed transfer can still have delivered a line containing a valid tag.
    curl_https() { printf '{"tag_name":"app/v2.9.0"}\n'; return 18; }
    rc=0
    result=$(hy2_get_version 2>/dev/null) || rc=$?
    [ "$rc" = 1 ] && [ -z "$result" ] || return 1
}

test_github_release_queries() {
    local getter expected_repo result response rc
    curl_https() {
        [ "${!#}" = "https://api.github.com/repos/$expected_repo/releases/latest" ] || return 22
        case " $* " in *' -fsSL --max-redirs 3 '*) ;; *) return 47 ;; esac
        printf '%s\n' "$response"
        return "$rc"
    }
    while read -r getter expected_repo; do
        response='{"author":{"tag_name":"ignored"},"tag_name":"v1.2.3","assets":[]}'
        rc=0
        [ "$("$getter")" = v1.2.3 ]
        rc=18
        if result=$("$getter" 2>/dev/null); then return 1; fi
        [ -z "$result" ]
        rc=0
        for response in '{"tag_name":"v1.2.3"' '{"tag_name":"v1.2.3/other"}' \
            '{"tag_name":"v1.0.0","tag_name":"v2.0.0"}' '{"nested":{"tag_name":"v1.0.0"}}'; do
            if result=$("$getter" 2>/dev/null); then return 1; fi
            [ -z "$result" ]
        done
    done <<'REPOS'
shadowtls_get_version ihciah/shadow-tls
vless_get_version XTLS/Xray-core
REPOS
}

test_release_query_hints() {
    local code hint
    pname() { echo "$1"; }
    pkey() { echo "$1"; }
    state_installed() { return 0; }
    state_get() { echo v1.0.0; }
    curl_https() { echo '{"tag_name":"invalid"}'; return "$code"; }
    while read -r code hint; do
        if inspect_update vless 2>/dev/null; then return 1; fi
        [ -z "$UPDATE_TARGET" ]
        [[ "$UPDATE_HINT" = *"$hint"* ]]
    done <<'ERRORS'
0 发布标签
6 DNS
7 无法连接
18 传输中断
22 请求限额
28 超时
47 跳转
60 证书
ERRORS
}

test_hy2_release_assets() {
    local ARCH
    download_https() {
        [ "$1" = "https://github.com/HyNetworks/hysteria/releases/download/app/v2.14.1/hysteria-linux-$ARCH" ] &&
            [ "$4" = HyNetworks/hysteria ] && [ "$5" = app/v2.14.1 ] || return 1
        printf '\177ELFraw' > "$2"
    }
    stat() { echo 5000001; }
    for ARCH in amd64 arm64; do
        stage_protocol_binary hy2 v2.14.1 "$TEST_ROOT/hy2-$ARCH" >/dev/null 2>&1
        [ -x "$TEST_ROOT/hy2-$ARCH" ]
    done
}

test_shadowtls_version_detection() {
    local bin="$TEST_ROOT/shadowtls-version"
    curl_https() { printf '{"tag_name":"v0.2.25"}\n'; }
    [ "$(shadowtls_get_version)" = v0.2.25 ]
    printf '#!/bin/sh\necho "shadow-tls 10.2.123" >&2\n' > "$bin"
    chmod 755 "$bin"
    [ "$(shadowtls_installed_version "$bin")" = v10.2.123 ]
    printf '#!/bin/sh\necho "version unavailable"\n' > "$bin"
    if shadowtls_installed_version "$bin"; then return 1; fi
    curl_https() { printf '{"tag_name":"unavailable"}\n'; }
    if shadowtls_get_version >/dev/null 2>&1; then return 1; fi
}

test_systemd_dollar_credentials_round_trip() {
    local raw='pre$VAR-${HOME}-$$-post' escaped unit dir="$TEST_ROOT/dollar-systemd"
    mkdir -p "$dir"
    SYSTEMD_DIR="$dir"
    PD_LISTEN_HOST=0.0.0.0
    escaped=$(systemd_escape_arg "$raw")
    [ "$escaped" = 'pre$$VAR-$${HOME}-$$$$-post' ]
    [ "$(systemd_unescape_arg "$escaped")" = "$raw" ]
    if systemd_unescape_arg '$VAR' >/dev/null 2>&1; then return 1; fi

    write_shadowtls_unit 443 53000 example.com:443 "$raw" --v3 /opt/shadowtls/shadow-tls
    unit="$SYSTEMD_DIR/shadowtls-snell.service"
    grep -Fq -- '--password pre$$VAR-$${HOME}-$$$$-post' "$unit"
    [ "$(unit_password_value "$unit")" = "$raw" ]
}

test_multiline_port_matching_and_recheck() {
    local mock="$TEST_ROOT/mock-port" counter="$TEST_ROOT/od-counter"
    mkdir -p "$mock"
    cat > "$mock/od" <<'MOCK'
#!/usr/bin/env bash
counter=${PD_TEST_OD_COUNTER:?}
n=0
[ ! -f "$counter" ] || n=$(cat "$counter")
n=$((n + 1)); echo "$n" > "$counter"
if [ "$n" -eq 1 ]; then echo 13456; else echo 13457; fi
MOCK
    chmod +x "$mock/od"
    export PD_TEST_OD_COUNTER="$counter"
    printf 'snell port=12000 status=installed\nhy2 port=23456 status=installed hop=1\n' > "$STATE_FILE"
    port_in_use() { return 1; }
    local picked
    picked=$(PATH="$mock:$PATH" rand_port)
    [ "$picked" = 23457 ]
    state_port_range_conflict 23456 23456 ""
}

test_transport_specific_verification() {
    local mock="$TEST_ROOT/mock-transport"
    mkdir -p "$mock"
    cat > "$mock/systemctl" <<'MOCK'
#!/usr/bin/env bash
[ "${1:-}" = is-active ] && exit 0
[ "${1:-}" = show ] && { echo 4242; exit 0; }
exit 1
MOCK
    cat > "$mock/ss" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
  *-ltnp*) echo 'LISTEN 0 128 0.0.0.0:12345 0.0.0.0:* users:(("demo",pid=4242,fd=3))' ;;
  *-lunp*) echo 'UNCONN 0 0 0.0.0.0:23456 0.0.0.0:* users:(("demo",pid=4242,fd=3))' ;;
  *-ltn*) echo 'LISTEN 0 128 0.0.0.0:12345 0.0.0.0:*' ;;
  *-lun*) echo 'UNCONN 0 0 0.0.0.0:23456 0.0.0.0:*' ;;
esac
MOCK
    chmod +x "$mock/systemctl" "$mock/ss"
    sleep() { :; }
    PATH="$mock:$PATH" verify_port 12345 demo tcp >/dev/null
    PATH="$mock:$PATH" verify_port 23456 demo udp >/dev/null
    if PATH="$mock:$PATH" ss_port_listening 12345 udp; then return 1; fi
    if PATH="$mock:$PATH" verify_port 9999 demo udp >/dev/null 2>&1; then return 1; fi
}

test_layered_transport_verification() {
    local calls="$TEST_ROOT/layer-calls" mock="$TEST_ROOT/mock-hop"
    verify_port() { printf '%s %s %s\n' "$1" "$2" "$3" >> "$calls"; return 0; }
    verify_shadowtls_stack 443 53000
    grep -q '^53000 snell tcp$' "$calls"
    grep -q '^443 shadowtls-snell tcp$' "$calls"

    mkdir -p "$mock"
    cat > "$mock/systemctl" <<'MOCK'
#!/usr/bin/env bash
[ "${1:-}" = is-active ] && exit 0
exit 1
MOCK
    cat > "$mock/nft" <<'MOCK'
#!/usr/bin/env bash
if [ "$*" = "list tables" ]; then echo "table inet pd_hy2_hop"; exit 0; fi
echo 'table inet pd_hy2_hop { chain prerouting { type nat hook prerouting priority dstnat; policy accept; udp dport 30000-30002 redirect to :30000 comment "PD-proxy:hy2-hop" } }'
MOCK
    chmod +x "$mock/systemctl" "$mock/nft"
    PATH="$mock:$PATH" verify_hy2_hop 30000 3
    if PATH="$mock:$PATH" verify_hy2_hop 30000 4 >/dev/null 2>&1; then return 1; fi
}

mock_hy2_hop() {
    local mock="$TEST_ROOT/hop-$1"
    mkdir -p "$mock/bin" "$mock/systemd"
    SYSTEMD_DIR="$mock/systemd"; STATE_FILE="$mock/state"
    export HOP_DIR="$mock" PATH="$mock/bin:$PATH"
    printf 'hy2 port=30000 hop=3 hop_owned=1 status=installed\n' > "$STATE_FILE"
    pdir() { echo "$HOP_DIR"; }
    pkey() { echo hy2; }
    pname() { echo Hysteria2; }
    psvc() { echo hysteria2; }
    systemctl() { echo "$*" >> "$HOP_DIR/systemctl"; }
    cat > "$mock/bin/nft" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
    "list tables")
        [ ! -e "$HOP_DIR/list-error" ] || exit 1
        if [ -e "$HOP_DIR/table" ]; then echo 'table inet pd_hy2_hop'; fi ;;
    "list table inet pd_hy2_hop")
        [ ! -e "$HOP_DIR/table-error" ] || exit 1
        cat "$HOP_DIR/table" ;;
    "delete table inet pd_hy2_hop")
        echo delete >> "$HOP_DIR/writes"
        [ ! -e "$HOP_DIR/delete-error" ] || exit 1
        rm "$HOP_DIR/table" ;;
    "-f -") cat >> "$HOP_DIR/writes" ;;
    *) exit 1 ;;
esac
MOCK
    chmod +x "$mock/bin/nft"
}

test_hy2_hop_runtime_guard() {
    mock_hy2_hop generated
    local helper="$HOP_DIR/hop.sh" unit="$SYSTEMD_DIR/pd-hy2-hop.service" mode
    setup_hy2_hop_rules 30000 3
    grep -Fxq "ExecStart=$helper apply" "$unit"
    grep -Fxq "ExecStop=$helper remove" "$unit"
    "$helper" apply
    grep -Fxq 'create table inet pd_hy2_hop' "$HOP_DIR/writes"
    grep -Fq 'udp dport 30000-30002 redirect to :30000 comment "PD-proxy:hy2-hop"' "$HOP_DIR/writes"
    : > "$HOP_DIR/writes"
    cat > "$HOP_DIR/table" <<'EOF'
table inet pd_hy2_hop {
    chain prerouting {
        type nat hook prerouting priority -100; policy accept;
        udp dport 30000-30002 redirect to :30000 comment "PD-proxy:hy2-hop"
    }
}
EOF
    "$helper" apply
    for mode in list-error table-error; do
        : > "$HOP_DIR/$mode"
        if "$helper" remove 2>/dev/null; then return 1; fi
        rm "$HOP_DIR/$mode"
    done
    cp "$HOP_DIR/table" "$HOP_DIR/safe"
    sed '/udp dport/a\
        tcp dport 12345 accept
' "$HOP_DIR/safe" > "$HOP_DIR/table"
    if "$helper" remove 2>/dev/null; then return 1; fi
    if "$helper" apply 2>/dev/null; then return 1; fi
    if clear_hy2_hop_rules >/dev/null 2>&1; then return 1; fi
    [ -e "$unit" ]
    sed 's/ comment "PD-proxy:hy2-hop"//' "$HOP_DIR/safe" > "$HOP_DIR/table"
    if "$helper" remove 2>/dev/null; then return 1; fi
    [ ! -s "$HOP_DIR/writes" ]
    cp "$HOP_DIR/safe" "$HOP_DIR/table"
    : > "$HOP_DIR/delete-error"
    if "$helper" remove 2>/dev/null; then return 1; fi
    rm "$HOP_DIR/delete-error"
    "$helper" remove
    [ ! -e "$HOP_DIR/table" ]
    clear_hy2_hop_rules
    [ ! -e "$unit" ]
}

test_hy2_hop_legacy_guard() {
    mock_hy2_hop legacy
    local unit="$SYSTEMD_DIR/pd-hy2-hop.service" nft_bin action
    nft_bin=$(command -v nft)
    cat > "$unit" <<EOF
[Unit]
Description=PD-proxy: Hysteria2 port hopping nft rules
[Service]
ExecStart=$nft_bin -f $HOP_DIR/hop.nft
ExecStop=-$nft_bin delete table inet pd_hy2_hop
EOF
    cat > "$HOP_DIR/hop.nft" <<'EOF'
table inet pd_hy2_hop {
  chain prerouting {
    type nat hook prerouting priority dstnat; policy accept;
    udp dport 30000-30002 redirect to :30000
  }
}
EOF
    cp "$HOP_DIR/hop.nft" "$HOP_DIR/table"
    hy2_hop_preflight
    : > "$HOP_DIR/list-error"
    if clear_hy2_hop_rules >/dev/null 2>&1; then return 1; fi
    rm "$HOP_DIR/list-error"
    echo 'chain foreign { }' >> "$HOP_DIR/table"
    for action in clear_hy2_hop_rules stop_service start_service restart_service; do
        if "$action" hy2 >/dev/null 2>&1; then return 1; fi
    done
    if setup_hy2_hop_rules 30000 3 >/dev/null 2>&1; then return 1; fi
    _PD_TXN_DIR="$HOP_DIR/snapshot"; _PD_TXN_PROTO=hy2
    if transaction_rollback >/dev/null 2>&1; then return 1; fi
    [ ! -e "$HOP_DIR/systemctl" ]
    [ ! -e "$HOP_DIR/writes" ]
    [ -e "$unit" ]
    cp "$HOP_DIR/hop.nft" "$HOP_DIR/table"
    setup_hy2_hop_rules 30000 3
    grep -Fxq 'stop pd-hy2-hop' "$HOP_DIR/systemctl"
    grep -Fxq "ExecStop=$HOP_DIR/hop.sh remove" "$unit"
}

test_unowned_firewall_rule_is_untouched() {
    local log="$TEST_ROOT/firewall-log"
    STATE_FILE="$PD_BASE_DIR/firewall-state"
    printf 'vless fw_backend=ufw fw_spec=443 fw_proto=tcp fw_owned= status=installed\n' > "$STATE_FILE"
    ufw() { printf called >> "$log"; return 0; }
    firewall_remove_owned vless
    [ ! -e "$log" ]
}

setup_upgrade_fixture() {
    UPGRADE_ROOT="$TEST_ROOT/upgrade-$1"
    BASE_DIR="$UPGRADE_ROOT/pd"
    SYSTEMD_DIR="$UPGRADE_ROOT/units"
    STATE_FILE="$BASE_DIR/state"
    UPGRADE_LOG="$UPGRADE_ROOT/actions"
    ARCH=amd64
    unset PD_SNELL_VERSION PD_SNELL_MODE PD_SNELL_MAJOR PD_STRICT_LATEST
    mkdir -p "$BASE_DIR" "$SYSTEMD_DIR"
    : > "$UPGRADE_LOG"
    pkey() { if [ "$1" = shadowtls ]; then echo snell; else echo "$1"; fi; }
    pdir() { echo "$UPGRADE_ROOT/$1"; }
    pbin() { echo "$UPGRADE_ROOT/$1/server"; }
    pname() { echo "$1"; }
    pdisk() { echo 1; }
    psvc() {
        case "$1" in shadowtls) echo shadowtls-snell ;; hy2) echo hysteria2 ;; vless) echo xray ;; *) echo "$1" ;; esac
    }
    local component
    for component in snell shadowtls hy2 vless; do
        mkdir -p "$(pdir "$component")"
        printf old > "$(pbin "$component")"
        printf 'Description=PD-proxy: fixture\nExecStart=%s\n' "$(pbin "$component")" > "$SYSTEMD_DIR/$(psvc "$component").service"
    done
    cat > "$STATE_FILE" <<'EOF'
snell status=installed version=v6.0.0b1 snell_major=6 shadowtls_enabled=1
hy2 status=installed version=v1.9.0 hop=0
vless status=installed version=v1.9.0
EOF
    manager_latest_version() { echo 4.10.0; }
    snell_manual_html() { echo '### v6.0.0rc2'; }
    shadowtls_installed_version() { echo v1.9.0; }
    shadowtls_get_version() { echo v1.10.0; }
    hy2_get_version() { echo v1.10.0; }
    vless_get_version() { echo v1.10.0; }
    check_disk() { :; }
    assert_owned_resources_safe() { :; }
    hy2_hop_preflight() { :; }
    stage_protocol_binary() {
        echo "stage $1 $2" >> "$UPGRADE_LOG"
        printf new > "$3"
        chmod 755 "$3"
    }
    systemctl() {
        echo "$*" >> "$UPGRADE_LOG"
        [ "${3:-}" != pd-hy2-hop ]
    }
    if [ "${2:-}" = real_verify ]; then return 0; fi
    verify_running_protocol() {
        echo "verify $*" >> "$UPGRADE_LOG"
        # 仅候选程序验证失败，回滚至旧程序后应再次核验。
        [ "${FAIL_VERIFY:-0}" = 0 ] || [ "$(cat "$(pbin "$component")")" = old ]
    }
}

setup_vless_fixture() {
    setup_upgrade_fixture "vless-$1"
    systemctl() {
        echo "$*" >> "$UPGRADE_LOG"
        case "$1" in
            show) echo "${VL_ACTIVE:-active}" ;;
            is-active) [ "${VL_ACTIVE:-active}" = active ] ;;
            restart) [ "${VL_FAIL_RESTART:-0}" = 0 ] ;;
        esac
    }
    VL_ROOT=$(pdir vless)
    state_set vless port 10443
    PD_LISTEN_HOST="::"
    PD_OPT_VLESS_DEST=origin.example:443
    PD_OPT_VLESS_SNI="sni.example,alt.example,sni.example"
    PD_OPT_VLESS_FP=chrome
    PD_OPT_VLESS_TRANSPORT=tcp
    cat > "$(pbin vless)" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
    x25519) printf 'PrivateKey: %043d\nPassword (PublicKey): %043d\n' 1 2 ;;
    run) echo "sensitive-diagnostic" >&2
         [ "$2" = -test ] && [ "$3" = -c ] && [ -s "$4" ] && [ ! -e "$4.invalid" ] ;;
    *) exit 1 ;;
esac
MOCK
    chmod 755 "$(pbin vless)"
    timeout() { shift 3; "$@"; }
    vless_configure 10443 fixture-id >/dev/null
    select_output_hosts() { OUTPUT_HOST4=192.0.2.10; OUTPUT_HOST6='[2001:db8::1]'; }
    gen_qr() { printf 'QR %s\n' "$1"; }
    output_header() { :; }; output_footer() { :; }
    vless_probe_target() { echo "probe $*" >> "$UPGRADE_LOG"; [ "${BAD_TLS:-0}" = 0 ]; }
    : > "$UPGRADE_LOG"
}

test_vless_sni_outputs() {
    setup_vless_fixture outputs
    local full plain
    full=$(vless_output 10443 fixture-id)
    plain=$(show_config_only vless)
    [ "$(grep -c 'sni=sni.example&fp=chrome' <<< "$full")" = 3 ]
    [ "$(grep -c 'sni=sni.example&fp=chrome' <<< "$plain")" = 2 ]
    [ "$(grep '^vless://' <<< "$full")" = "$plain" ]
    [[ "$plain" == *'@[2001:db8::1]:10443?'* ]]
    jq -e '.inbounds[0].streamSettings.realitySettings.serverNames == ["alt.example","sni.example"]' "$VL_ROOT/config.json" >/dev/null
    printf 'wrong.example\n' > "$VL_ROOT/.sni"
    if show_config_only vless >/dev/null 2>&1; then return 1; fi
}

test_vless_legacy_default() {
    setup_vless_fixture legacy
    PD_OPT_VLESS_SNI="origin.example,another.example"
    vless_configure 10443 fixture-id >/dev/null
    rm "$VL_ROOT/.sni"
    local output
    output=$(show_config_only vless)
    [[ "$output" == *'sni=origin.example&'* ]]
    [ ! -e "$VL_ROOT/.sni" ]
    PD_VLESS_DEST=custom.example:443
    unset PD_VLESS_SNI
    ( source "$TEST_SCRIPT"; [ "$PD_OPT_VLESS_SNI" = custom.example ] )
}

test_vless_input_rules() {
    local invalid
    vless_valid_names 'first.example,second.example'
    vless_valid_dest 'origin.example:65535'
    for invalid in 'first.example,' 'bad..example' 'a.example,,b.example' 'a.example&sid=x' '-a.example' 'localhost' '192.0.2.1'; do
        if vless_valid_names "$invalid"; then return 1; fi
    done
    for invalid in 'example.org' 'a.example:0' 'a.example:65536' 'a.example:80:443' 'a.example:0001'; do
        if vless_valid_dest "$invalid"; then return 1; fi
    done
    setup_vless_fixture inputs
    vless_prepare_install >/dev/null
    grep -Fxq 'probe origin.example:443 sni.example' "$UPGRADE_LOG"
    PD_OPT_VLESS_FP=invalid
    if vless_prepare_install >/dev/null 2>&1; then return 1; fi
    PD_OPT_VLESS_FP=chrome
    if BAD_TLS=1 vless_prepare_install >/dev/null 2>&1; then return 1; fi
}

test_vless_target_probe() {
    local mode msg
    timeout() {
        [[ "$*" = '-k 2 8 openssl s_client -connect target.example:8443 -servername actual.example -verify_hostname actual.example -verify_return_error -tls1_3 -alpn h2 -no_ign_eof' ]] || return 1
        echo sensitive-diagnostic
        case "$mode" in
            timeout) return 124 ;;
            cert) echo 'certificate verify failed'; return 1 ;;
            dns) echo BIO_lookup; return 1 ;;
            tcp) echo connect:errno; return 1 ;;
            tls) return 1 ;;
        esac
        [ "$mode" = no_h2 ] || echo 'ALPN protocol: h2'
        [ "$mode" = no_cert ] || echo 'Verify return code: 0 (ok)'
        return 0
    }
    mode=success
    vless_probe_target target.example:8443 actual.example
    for mode in timeout cert dns tcp tls no_h2 no_cert; do
        if msg=$(vless_probe_target target.example:8443 actual.example 2>&1); then return 1; fi
        [[ -n "$msg" && "$msg" != *sensitive-diagnostic* ]]
    done
}

test_vless_preflight_before_stop() {
    setup_vless_fixture preflight
    local out
    stage_protocol_binary() {
        echo "stage $1 $2" >> "$UPGRADE_LOG"
        cp "$(pbin vless)" "$3"
        chmod 755 "$3"
    }
    touch "$VL_ROOT/config.json.invalid"
    if out=$(vless_test_config "$(pbin vless)" "$VL_ROOT/config.json" 2>&1); then return 1; fi
    [[ "$out" != *sensitive-diagnostic* ]]
    if upgrade_protocol vless >/dev/null 2>&1; then return 1; fi
    grep -q '^stage vless ' "$UPGRADE_LOG"
    if grep -Eq '^(stop|start|restart) ' "$UPGRADE_LOG"; then return 1; fi
    [ "$(state_get vless version)" = v1.9.0 ]
}

vless_fixture_change() {
    vless_reconfigure new.example:8443 chosen.example firefox "$PD_OPT_VLESS_DEST" "$PD_OPT_VLESS_SNI" chrome
}

test_vless_change() {
    setup_vless_fixture change
    local original updated
    original=$(jq -c 'del(.inbounds[0].streamSettings.realitySettings | .dest,.serverNames)' "$VL_ROOT/config.json")
    vless_fixture_change >/dev/null
    updated=$(jq -c 'del(.inbounds[0].streamSettings.realitySettings | .dest,.serverNames)' "$VL_ROOT/config.json")
    [ "$original" = "$updated" ]
    grep -Fxq 'probe new.example:8443 chosen.example' "$UPGRADE_LOG"
    grep -Fxq 'restart xray' "$UPGRADE_LOG"
    grep -Fxq 'verify vless' "$UPGRADE_LOG"
    if grep -E 'snell|hysteria|shadowtls' "$UPGRADE_LOG"; then return 1; fi
    [[ "$(show_config_only vless)" == *'sni=chosen.example&fp=firefox'* ]]
    if vless_fixture_change >/dev/null 2>&1; then return 1; fi
    [ "$(grep -c '^restart ' "$UPGRADE_LOG")" = 1 ]
}

test_vless_change_rejected() {
    setup_vless_fixture rejected
    cp -R "$VL_ROOT" "$UPGRADE_ROOT/before"
    if BAD_TLS=1 vless_fixture_change >/dev/null 2>&1; then return 1; fi
    if VL_ACTIVE=activating vless_fixture_change >/dev/null 2>&1; then return 1; fi
    vless_test_config() { return 1; }
    if vless_fixture_change >/dev/null 2>&1; then return 1; fi
    diff -qr "$UPGRADE_ROOT/before" "$VL_ROOT" >/dev/null
    if grep -Eq '^(stop|start|restart) ' "$UPGRADE_LOG"; then return 1; fi
}

test_vless_change_rollback() {
    local mode rc
    for mode in restart verify; do
        setup_vless_fixture "rollback-$mode"
        cp -R "$VL_ROOT" "$UPGRADE_ROOT/before"
        cp "$STATE_FILE" "$UPGRADE_ROOT/old-state"
        VL_FAIL_RESTART=0
        [ "$mode" != restart ] || VL_FAIL_RESTART=1
        verify_running_protocol() { [ "$mode" != verify ] || [ "${2:-}" = verify_only ]; }
        set +e
        ( set -e; vless_fixture_change ) > "$UPGRADE_ROOT/log" 2>&1
        rc=$?
        set -e
        [ "$rc" -ne 0 ]
        grep -q '已恢复事务前状态' "$UPGRADE_ROOT/log"
        diff -qr "$UPGRADE_ROOT/before" "$VL_ROOT" >/dev/null
        cmp "$STATE_FILE" "$UPGRADE_ROOT/old-state"
        grep -Fxq 'start xray' "$UPGRADE_LOG"
    done
}

test_vless_change_inactive_and_fp() {
    setup_vless_fixture inactive
    local d="$PD_OPT_VLESS_DEST" n="$PD_OPT_VLESS_SNI"
    cp "$VL_ROOT/config.json" "$UPGRADE_ROOT/original"
    vless_reconfigure "$d" "$n" ios "$d" "$n" chrome >/dev/null
    vless_reconfigure "$d" "$n" ios "$d" "$n" ios >/dev/null
    [ ! -s "$UPGRADE_LOG" ]
    cmp "$VL_ROOT/config.json" "$UPGRADE_ROOT/original"
    VL_ACTIVE=inactive
    vless_reconfigure new.example:443 new.example ios "$d" "$n" ios >/dev/null
    if grep -Eq '^(stop|start|restart) ' "$UPGRADE_LOG"; then return 1; fi
    [ "$(cat "$VL_ROOT/.sni")" = new.example ]
}

test_vless_menu() {
    setup_vless_fixture menu
    run_write_locked() { echo "$*" >> "$UPGRADE_LOG"; }
    if menu_vless_edit <<< $'new.example:443\n\n\nno' >/dev/null; then return 1; fi
    [ ! -s "$UPGRADE_LOG" ]
    menu_vless_edit <<< $'new.example:443\n\n\nyes' >/dev/null
    grep -q '^vless_reconfigure new.example:443 new.example chrome ' "$UPGRADE_LOG"
    prompt_protocol_port() { :; }
    menu_vless_config <<< $'5\nnew.example:8443\nsni.example\n4' >/dev/null
    [ "$PD_OPT_VLESS_DEST $PD_OPT_VLESS_SNI $PD_OPT_VLESS_FP" = "new.example:8443 sni.example ios" ]
}

test_vless_doctor() {
    setup_vless_fixture doctor
    doctor_add() { printf '%s %s %s\n' "$@"; }
    local checks
    checks=$(doctor_protocol_extra vless 10443)
    [[ "$checks" == *'vless.config ok'* && "$checks" == *'vless.profile ok'* && "$checks" == *'vless.target ok'* ]]
    printf wrong.example > "$VL_ROOT/.sni"
    touch "$VL_ROOT/config.json.invalid"
    checks=$(BAD_TLS=1 doctor_protocol_extra vless 10443)
    [[ "$checks" == *'vless.config fail'* && "$checks" == *'vless.profile fail'* && "$checks" == *'vless.target warn'* ]]
    [[ "$checks" != *sensitive-diagnostic* && "$checks" != *fixture-id* ]]
}

test_upgrade_rejects_stale_backup_before_stop() {
    setup_upgrade_fixture stale
    printf stale > "$(pbin vless).bak"
    if upgrade_protocol vless >/dev/null 2>&1; then return 1; fi
    [ ! -s "$UPGRADE_LOG" ]
    [ "$(cat "$(pbin vless).bak")" = stale ]
}

test_upgrade_stops_when_backup_creation_fails() {
    setup_upgrade_fixture backup
    vless_test_config() { :; }
    cp() { return 1; }
    if upgrade_protocol vless > "$UPGRADE_ROOT/result" 2>&1; then return 1; fi
    grep -q '事务备份失败' "$UPGRADE_ROOT/result"
    [ "$(cat "$(pbin vless)")" = old ]
    [ "$(cat "$UPGRADE_LOG")" = 'stage vless v1.10.0' ]
}

test_update_checks_read_only_and_partial_failure() {
    setup_upgrade_fixture check
    local output rc=0
    cp "$STATE_FILE" "$UPGRADE_ROOT/original"
    output=$(check_updates)
    grep -Fq "PD 管理脚本  v$VERSION → v4.10.0" <<< "$output"
    grep -Fq 'v6.0.0b1 → v6.0.0rc2  RC' <<< "$output"
    [ "$(grep -c '可更新' <<< "$output")" = 5 ]
    rm "$SYSTEMD_DIR/shadowtls-snell.service"
    shadowtls_get_version() { echo unexpected >> "$UPGRADE_LOG"; }
    snell_manual_html() { echo '### v6.0.0 Beta'; }
    hy2_get_version() { return 1; }
    output=$(check_updates) || rc=$?
    [ "$rc" = 1 ]
    grep -Fq 'v6.0.0  Beta' <<< "$output"
    if grep -Fq '未安装' <<< "$output"; then return 1; fi
    grep -Fq 'hy2  v1.9.0  版本查询失败' <<< "$output"
    grep -Fq 'VLESS Reality (Xray)  v1.9.0 → v1.10.0' <<< "$output"
    snell_manual_html() { echo '### v6.0.0'; }
    inspect_update snell
    [ "$UPDATE_CHANNEL" = 发布类型待确认 ]
    snell_manual_html() { echo '### v6.0.0 Stable'; }
    inspect_update snell
    [ "$UPDATE_CHANNEL" = 正式版 ]
    snell_manual_html() { :; }
    snell_probe_latest() { echo unexpected >> "$UPGRADE_LOG"; }
    if inspect_update snell 2>/dev/null; then return 1; fi
    cmp "$STATE_FILE" "$UPGRADE_ROOT/original"
    [ "$(find "$BASE_DIR" -type f | wc -l)" -eq 1 ]
    [ ! -s "$UPGRADE_LOG" ]
}

test_update_menu_confirmation() {
    setup_upgrade_fixture confirm
    manager_latest_version() { echo checked >> "$UPGRADE_ROOT/checks"; echo 4.10.0; }
    run_write_locked() { echo "$* manager=${PD_EXPECTED_MANAGER_VERSION:-}" >> "$UPGRADE_LOG"; }
    menu_pause() { :; }
    ( menu_update_center ) > "$UPGRADE_ROOT/preview" < <(printf '2 3\n2\nn N\n\n3\nB\nH\n7\nQ\n')
    grep -Fq '当前 v6.0.0b1 → 目标 v6.0.0rc2' "$UPGRADE_ROOT/preview"
    grep -Fq '只切换 ShadowTLS' "$UPGRADE_ROOT/preview"
    [ ! -s "$UPGRADE_LOG" ]
    [ "$(cat "$UPGRADE_ROOT/checks")" = checked ]
    ( menu_update_center ) >/dev/null < <(printf '3\ny\nQ\n')
    grep -Fq 'upgrade_protocol shadowtls v1.9.0|v1.10.0|正式版|shadowtls' "$UPGRADE_LOG"
    ( menu_update_center ) >/dev/null < <(printf '1\ny\n')
    grep -Fxq 'self_install manager=4.10.0' "$UPGRADE_LOG"
    [ "$(wc -l < "$UPGRADE_LOG")" -eq 2 ]
}

test_update_cli_entry_points() {
    local dir="$TEST_ROOT/update-cli" script="$TEST_ROOT/update-cli/entry.sh" output rc
    mkdir -p "$dir/bin" "$dir/pd"
    export PD_BASE_DIR="$dir/pd" PD_STATE_FILE="$dir/pd/state" PD_INSTALLED_BIN="$dir/bin/pd"
    export PD_SYSTEMD_DIR="$dir/units" PD_LOCK_FILE="$dir/lock" PD_TEST_MODE=0
    unset PD_SCRIPT_URL PD_SCRIPT_SHA256 PD_STRICT_CHECKSUM PD_UPDATE PD_EXPECTED_MANAGER_VERSION
    # 在 CLI 和它重新加载的写进程中都隔离系统命令，保留真实参数解析、版本校验与脚本替换。
    cat > "$dir/mocks" <<'MOCK'
check_root() { :; }
detect_os() { :; }
write_lock_acquire() { echo lock >> "$BASE_DIR/actions"; }
write_lock_release() { :; }
systemctl() { echo unexpected >> "$BASE_DIR/actions"; return 1; }
get_ip() { echo unexpected >> "$BASE_DIR/actions"; return 1; }
get_mem() { :; }
show_status() { ui_measure; echo local-status; }
curl_https() { sed 's/^VERSION=.*/VERSION="4.10.0"/' "$BASE_DIR/install.sh" > "${!#}"; }
pname() { echo "$1"; }
pkey() { echo "$1"; }
upgrade_protocol() { printf 'upgrade %s\n' "$1" >> "$BASE_DIR/actions"; }
MOCK
    # 只在这个模拟入口中允许用标准输入发送菜单退出键。
    awk -v mocks="$dir/mocks" '
        /^if .*PD_TEST_MODE.*! -t 0/ { print "if false; then"; next }
        /^# 注册协议表/ { while ((getline line < mocks) > 0) print line; close(mocks); injected=1 }
        { print }
        END { if (!injected) exit 1 }
    ' "$TEST_SCRIPT" > "$script"
    chmod +x "$script"
    cp "$ROOT/install.sh" "$PD_BASE_DIR/install.sh"
    [ "$("$script" --version)" = "PD-proxy v$VERSION" ]
    output=$("$script" --help)
    if grep -Eiq 'anytls|sing-box|certbot|bbr|xanmod|speedtest' <<< "$output"; then return 1; fi
    local action
    for action in --bbr --bbrv3; do
        rc=0
        "$script" "$action" >/dev/null 2>&1 || rc=$?
        [ "$rc" = 2 ]
    done
    for action in --install --uninstall --upgrade --config --restart --stop --start --log; do
        if "$script" "$action" anytls > /dev/null 2>&1; then return 1; fi
    done
    [ ! -e "$PD_BASE_DIR/actions" ]
    grep -Fq -- '--check-update' <<< "$output"
    grep -Fq -- '--forward-refresh' <<< "$output"
    grep -Fq 'shadowtls' <<< "$output"
    grep -Fq 'unshaped（保留加密）' <<< "$output"
    grep -Fq '[7] 迁移' <<< "$output"
    grep -Fq '[2] 切换 default / unshaped' <<< "$output"
    [ "$("$script" --status)" = local-status ]
    output=$("$script" --check-update)
    grep -Fq 'sudo pd --update' <<< "$output"
    if grep -Fq '未安装' <<< "$output"; then return 1; fi
    rc=0
    "$script" --check-update extra >/dev/null 2>&1 || rc=$?
    [ "$rc" = 2 ]
    [ ! -e "$PD_BASE_DIR/actions" ] && [ ! -e "$PD_STATE_FILE" ] || return 1
    output=$("$script" <<< Q)
    grep -q local-status <<< "$output"
    if grep -q unexpected "$PD_BASE_DIR/actions"; then return 1; fi
    "$script" --update >/dev/null
    [ "$(script_file_version "$PD_INSTALLED_BIN")" = 4.10.0 ]
    grep -Fq " manager $VERSION 4.10.0" "$PD_BASE_DIR/update-history"
    "$script" --upgrade shadowtls
    "$script" --upgrade xray
    [ "$(cat "$PD_BASE_DIR/actions")" = $'lock\nlock\nlock\nupgrade shadowtls\nlock\nupgrade vless' ]
}

test_upgrade_unchanged_or_changed_offer() {
    setup_upgrade_fixture skip
    snell_manual_html() { echo '### v6.0.0b1'; }
    upgrade_protocol snell >/dev/null
    if upgrade_protocol hy2 'v1.9.0|v1.10.1|正式版|hy2' >/dev/null 2>&1; then return 1; fi
    hy2_get_version() { echo v1.8.0; }
    if upgrade_protocol hy2 >/dev/null 2>&1; then return 1; fi
    stage_protocol_binary() { return 1; }
    if upgrade_protocol vless >/dev/null 2>&1; then return 1; fi
    [ ! -s "$UPGRADE_LOG" ]
    [ ! -e "$BASE_DIR/update-history" ]
    [ "$(update_version_order v6.0.0rc2 v6.0.0)" = newer ]
    [ "$(update_version_order v6.0.0rc2 v6.0.0b7)" = older ]
    [ "$(update_version_order v1.2.3-rc.2 v1.2.3-rc.1)" = older ]
    [ "$(update_version_order v1.2.3-beta.2 v1.2.3-beta.10)" = newer ]
    [ "$(update_version_order v1.2.3-rc.2 v1.2.3rc2)" = same ]
    [ "$(update_version_order v1.0.0 1.0.0)" = same ]
    if update_version_order v1.0.0 invalid >/dev/null; then return 1; fi
}

test_upgrade_protocol_isolation() {
    vless_test_config() { :; }
    local component svc
    for component in hy2 vless; do
        setup_upgrade_fixture "success-$component"
        svc=$(psvc "$component")
        upgrade_protocol "$component" > "$UPGRADE_ROOT/output"
        [ "$(head -n 1 "$UPGRADE_LOG")" = "stage $component v1.10.0" ]
        grep -Fxq "stop $svc" "$UPGRADE_LOG"
        grep -Fxq "start $svc" "$UPGRADE_LOG"
        if grep -Eq 'snell|shadowtls' "$UPGRADE_LOG"; then return 1; fi
        [ "$(cat "$(pbin "$component")")" = new ]
        [ "$(state_get "$component" version)" = v1.10.0 ]
        grep -q " $component 1.9.0 1.10.0$" "$BASE_DIR/update-history"
    done
}

test_upgrade_rollback_isolated() {
    vless_test_config() { :; }
    local component rc
    for component in hy2 vless shadowtls snell; do
        setup_upgrade_fixture "rollback-$component"
        cp "$STATE_FILE" "$UPGRADE_ROOT/original"
        set +e
        ( set -e; FAIL_VERIFY=1 upgrade_protocol "$component" ) > "$UPGRADE_ROOT/output" 2>&1
        rc=$?
        set -e
        [ "$rc" -ne 0 ]
        grep -q '已恢复事务前状态' "$UPGRADE_ROOT/output"
        [ "$(cat "$(pbin "$component")")" = old ]
        cmp "$STATE_FILE" "$UPGRADE_ROOT/original"
        [ ! -e "$BASE_DIR/update-history" ]
        case "$component" in
            snell) grep -Fxq 'start shadowtls-snell' "$UPGRADE_LOG" ;;
            shadowtls) if grep -Eq '^(start|stop|restart|enable|disable) snell$' "$UPGRADE_LOG"; then return 1; fi ;;
            *) if grep -Eq 'snell|shadowtls' "$UPGRADE_LOG"; then return 1; fi ;;
        esac
    done
}

test_failed_rollback_preserves_backup() {
    local fault recovery rc
    for fault in copy manifest verify inactive; do
        setup_upgrade_fixture "recovery-$fault"
        cp "$STATE_FILE" "$UPGRADE_ROOT/original"
        rc=0
        (
            trap 'cleanup_tmpfiles_from 0' EXIT
            transaction_begin vless || exit 91
            fault_after_change() { printf new > "$(pbin vless)"; return 23; }
            case "$fault" in
                copy)
                    cp() {
                        if [[ "$2" = */items/proto_dir ]]; then return 1; fi
                        command cp "$@"
                    } ;;
                manifest) : > "$_PD_TXN_DIR/manifest" ;;
                verify) verify_running_protocol() { return 1; } ;;
                inactive) systemctl() { [ "$1" != is-active ]; } ;;
            esac
            transaction_run fault_after_change
        ) > "$UPGRADE_ROOT/result" 2>&1 || rc=$?
        [ "$rc" = 23 ]
        recovery=$(find "$BASE_DIR" -type d -name '.recovery-*')
        [ -d "$recovery" ]
        [ -z "$(find "$recovery" -prune ! -perm 700 -print)" ]
        grep -Fq "已保留备份于 $recovery" "$UPGRADE_ROOT/result"
        grep -Fq 'sudo pd --doctor' "$UPGRADE_ROOT/result"
        if grep -Fq '已恢复事务前状态' "$UPGRADE_ROOT/result"; then return 1; fi
        [ "$(cat "$recovery/items/proto_dir/server")" = old ]
        cmp -s "$recovery/state" "$UPGRADE_ROOT/original"
        [ -z "$(find "$UPGRADE_ROOT" -name '*.pd-restore-*')" ]
        if [ "$fault" = copy ] || [ "$fault" = manifest ]; then
            [ "$(cat "$(pbin vless)")" = new ]
        else
            [ "$(cat "$(pbin vless)")" = old ]
        fi
    done
}

test_recovery_cleanup_and_stopped_service() {
    setup_upgrade_fixture stopped-recovery
    systemctl() {
        echo "$*" >> "$UPGRADE_LOG"
        case "$1" in is-active|is-enabled) return 1 ;; esac
    }
    transaction_begin vless
    printf new > "$(pbin vless)"
    transaction_rollback > "$UPGRADE_ROOT/result" 2>&1
    cleanup_tmpfiles_from 0
    [ "$(cat "$(pbin vless)")" = old ]
    if grep -Eq '^(start|verify) ' "$UPGRADE_LOG"; then return 1; fi
    [ -z "$(find "$UPGRADE_ROOT" \( -name '.recovery-*' -o -name '*.pd-restore-*' \))" ]
}

test_rollback_respects_stopped_frontend() {
    setup_snell_mode_fixture stopped-front
    systemctl() {
        echo "$*" >> "$UPGRADE_LOG"
        [ "${3:-}" != shadowtls-snell ]
    }
    transaction_begin snell
    transaction_rollback > "$UPGRADE_ROOT/result" 2>&1
    grep -Fq '已恢复事务前状态' "$UPGRADE_ROOT/result"
    grep -Fxq 'verify 53000 snell' "$UPGRADE_LOG"
    if grep -Eq '^(verify 443|start shadowtls-snell)' "$UPGRADE_LOG"; then return 1; fi
}

test_config_address_failure_message() {
    local ALL_PROTOS=snell result rc=0
    pkey() { echo snell; }; pname() { echo Snell; }
    pdir() { echo "$TEST_ROOT"; }
    state_installed() { return 0; }; state_get() { echo 443; }
    conf_value() { echo fixture; }
    snell_output() { err "无法确认公网 IPv4"; return 1; }
    result=$(show_config 2>&1) || rc=$?
    [ "$rc" = 1 ]
    [[ "$result" = *"无法确认公网 IPv4"* && "$result" != *"凭据缺失"* ]]
}

test_shadowtls_upgrades_independently() {
    setup_upgrade_fixture shadow
    cp "$STATE_FILE" "$UPGRADE_ROOT/original"
    upgrade_protocol shadowtls >/dev/null
    cmp "$STATE_FILE" "$UPGRADE_ROOT/original"
    grep -Fxq 'verify snell verify_only' "$UPGRADE_LOG"
    if grep -Eq '^(start|stop|restart|enable|disable) snell$' "$UPGRADE_LOG"; then return 1; fi
    [ "$(cat "$(pbin snell)")" = old ]
    [ "$(cat "$(pbin shadowtls)")" = new ]
    setup_upgrade_fixture snell
    upgrade_protocol snell >/dev/null
    grep -Fxq 'start shadowtls-snell' "$UPGRADE_LOG"
    [ "$(cat "$(pbin shadowtls)")" = old ]
    [ "$(state_get snell version)" = v6.0.0rc2 ]
    [ "$(state_get snell snell_major)" = 6 ]
    [ "$(state_get snell shadowtls_enabled)" = 1 ]
}

test_shadowtls_preflight_and_reconfigure() {
    setup_upgrade_fixture shadow_preflight
    local unit="$SYSTEMD_DIR/shadowtls-snell.service"
    echo "ExecStart=/unowned/server" >> "$unit"
    if inspect_update shadowtls; then return 1; fi
    printf 'Description=PD-proxy: fixture\nExecStart=%s\n' "$(pbin shadowtls)" > "$unit"
    systemctl() { echo "$*" >> "$UPGRADE_LOG"; return 1; }
    if upgrade_protocol shadowtls >/dev/null 2>&1; then return 1; fi
    grep -Fxq 'is-active --quiet snell' "$UPGRADE_LOG"
    if grep -Eq '^(stop|start|restart) ' "$UPGRADE_LOG"; then return 1; fi
    [ "$(cat "$(pbin shadowtls)")" = old ]
    chmod 755 "$(pbin shadowtls)"
    systemctl() { :; }
    write_shadowtls_unit() { [ "$6" = "$(pbin shadowtls)" ]; }
    install_shadowtls() { echo unexpected >> "$UPGRADE_LOG"; return 1; }
    rand_pass() { echo fixture; }
    snell_shadowtls_configure 443 53000 >/dev/null
    if grep -q unexpected "$UPGRADE_LOG"; then return 1; fi
}

setup_snell_mode_fixture() {
    setup_upgrade_fixture "mode-$1" real_verify
    SNELL_CONF="$(pdir snell)/snell.conf"
    SHADOW_UNIT="$SYSTEMD_DIR/shadowtls-snell.service"
    PD_LISTEN_FAMILY=dual
    PD_OPT_SNELL_MAJOR=6
    PD_OPT_SNELL_MODE=shadowtls
    PD_OPT_SNELL_V6_MODE=default
    PD_SNELL_PORT=443
    has_ipv6() { return 0; }
    bindv6only_value() { echo 0; }
    prepare_listen_family
    verify_port() { echo "verify $1 $2" >> "$UPGRADE_LOG"; }
    service_port_family_probe() {
        if [ "${FAIL_IPV6:-0}" = 1 ] && [ "$4" = ipv6 ] && [ "$(snell_current_mode)" = unshaped ]; then
            echo 0
        else
            echo 1
        fi
    }
    select_output_hosts() { OUTPUT_HOST4=203.0.113.10; OUTPUT_HOST6=2001:db8::42; }
    output_header() { :; }; output_footer() { :; }
    snell_shadowtls_configure() {
        write_shadowtls_unit "$1" "$2" example.com:443 fixture --v3 "$(pbin shadowtls)"
    }
    snell_configure 53000 fixture 127.0.0.1 unsafe-raw
    snell_shadowtls_configure 443 53000
    state_set_fields snell port=443 shadowtls_backend_port=53000 snell_mode=unsafe-raw \
        snell_mode_before_shadowtls=default listen_family=dual
}

test_snell_new_install_modes() {
    setup_snell_mode_fixture install
    require_public_endpoint() { :; }; install_deps() { :; }; install_qrencode() { :; }
    port_in_use() { return 1; }; state_port_range_conflict() { return 1; }
    rand_pass() { echo fixture; }; snell_get_version() { echo "v$1.0.0"; }
    snell_download() { :; }; write_systemd() { :; }; register_and_start() { :; }; firewall_add() { :; }
    local output
    for PD_OPT_SNELL_MAJOR in 6 5 4; do
        : > "$STATE_FILE"
        rm -f "$SHADOW_UNIT"
        install_protocol_impl snell > "$UPGRADE_ROOT/result"
        output=$(cat "$UPGRADE_ROOT/result")
        if [ "$PD_OPT_SNELL_MAJOR" = 6 ]; then
            [ "$(snell_current_mode)" = unshaped ]
            [ "$(state_get snell snell_mode)" = unshaped ]
            [ "$(state_get snell snell_mode_before_shadowtls)" = default ]
            [ "$(grep -c 'version=6, mode=unshaped,.*shadow-tls-version=3' <<< "$output")" = 2 ]
        else
            [ -z "$(snell_current_mode)" ]
            if grep -q 'mode=' <<< "$output"; then return 1; fi
        fi
    done
    PD_OPT_SNELL_MAJOR=6; PD_OPT_SNELL_MODE=standard
    rm -f "$SHADOW_UNIT"
    for PD_OPT_SNELL_V6_MODE in default unshaped; do
        : > "$STATE_FILE"
        install_protocol_impl snell >/dev/null
        [ "$(snell_current_mode)" = "$PD_OPT_SNELL_V6_MODE" ]
    done
}

test_snell_enable_preserves_mode() {
    setup_snell_mode_fixture enable
    snell_allocate_backend_port() { echo 53000; }
    local original
    for original in default unshaped; do
        rm -f "$SHADOW_UNIT"
        snell_configure 443 fixture auto "$original"
        snell_enable_shadowtls >/dev/null
        [ "$(snell_current_mode)" = unshaped ]
        [ "$(state_get snell snell_mode_before_shadowtls)" = "$original" ]
        [ "$(conf_value psk "$SNELL_CONF")" = fixture ]
        [ "$(conf_value listen "$SNELL_CONF")" = 127.0.0.1:53000 ]
    done
}

test_snell_restore_direct_mode() {
    local original
    for original in default unshaped; do
        setup_snell_mode_fixture "restore-$original"
        [ "$(pdir shadowtls)" = "$TEST_ROOT/upgrade-mode-restore-$original/shadowtls" ]
        printf 'PD-proxy owned resource\n' > "$(pdir shadowtls)/.pd-proxy-owned"
        state_set snell snell_mode_before_shadowtls "$original"
        snell_migrate_shadowtls_mode >/dev/null
        snell_disable_shadowtls >/dev/null
        [ ! -e "$SHADOW_UNIT" ]
        [ "$(snell_current_mode)" = "$original" ]
        [ "$(state_get snell snell_mode)" = "$original" ]
        [ "$(state_get snell shadowtls_enabled)" = 0 ]
        [ "$(conf_value psk "$SNELL_CONF")" = fixture ]
        [ "$(conf_value listen "$SNELL_CONF")" = '[::]:443' ]
    done
}

test_snell_legacy_migration() {
    setup_snell_mode_fixture migrate
    printf '# preserved\n' >> "$SNELL_CONF"
    cp "$SHADOW_UNIT" "$UPGRADE_ROOT/original-unit"
    sed 's/^mode = unsafe-raw$/mode = unshaped/' "$SNELL_CONF" > "$UPGRADE_ROOT/expected"
    install_protocol snell >/dev/null
    [ "$(snell_current_mode)" = unsafe-raw ]
    local output
    output=$(show_config_only snell)
    [ "$(grep -c 'mode=unsafe-raw' <<< "$output")" = 2 ]
    snell_migrate_shadowtls_mode >/dev/null
    cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/expected"
    cmp -s "$SHADOW_UNIT" "$UPGRADE_ROOT/original-unit"
    [ "$(state_get snell snell_mode)" = unshaped ]
    [ "$(state_get snell snell_mode_before_shadowtls)" = default ]
    [ "$(state_get snell version)" = v6.0.0b1 ]
    output=$(show_config_only snell)
    [ "$(grep -c 'mode=unshaped' <<< "$output")" = 2 ]
    if snell_migrate_shadowtls_mode >/dev/null 2>&1; then return 1; fi
    [ "$(grep -Ec '^(start|stop|restart) ' "$UPGRADE_LOG")" = 1 ]
    grep -Fxq 'restart snell shadowtls-snell' "$UPGRADE_LOG"
}

test_snell_migration_rollback() {
    setup_snell_mode_fixture rollback
    cp "$STATE_FILE" "$UPGRADE_ROOT/original-state"
    cp "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
    FAIL_IPV6=1
    if snell_migrate_shadowtls_mode > "$UPGRADE_ROOT/result" 2>&1; then return 1; fi
    grep -q '已恢复事务前状态' "$UPGRADE_ROOT/result"
    grep -Fxq 'restart snell shadowtls-snell' "$UPGRADE_LOG"
    cmp -s "$STATE_FILE" "$UPGRADE_ROOT/original-state"
    cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
    grep -Fxq 'start shadowtls-snell' "$UPGRADE_LOG"
    grep -Fxq 'start snell' "$UPGRADE_LOG"
}

test_snell_migration_guards() {
    setup_snell_mode_fixture guards
    state_set snell snell_major 5
    if snell_migrate_shadowtls_mode >/dev/null 2>&1; then return 1; fi
    state_set_fields snell snell_major=6 shadowtls_backend_port=53001
    if snell_migrate_shadowtls_mode >/dev/null 2>&1; then return 1; fi
    state_set snell shadowtls_backend_port 53000
    echo 'mode = default' >> "$SNELL_CONF"
    if snell_migrate_shadowtls_mode >/dev/null 2>&1; then return 1; fi
    [ "$(snell_current_mode)" = unsafe-raw ]
    if grep -Eq '^(start|stop|restart) ' "$UPGRADE_LOG"; then return 1; fi
}

test_snell_migration_menu() {
    setup_snell_mode_fixture menu
    systemctl() { echo active; }
    run_write_locked() { echo "$1" >> "$UPGRADE_LOG"; }
    menu_pause() { :; }
    doctor_add() { echo "$1 $2"; }
    local output
    output=$(doctor_protocol_extra snell)
    grep -Fxq 'snell.mode warn' <<< "$output"
    ( menu_snell_manage ) <<< $'7\n\nQ' > "$UPGRADE_ROOT/result"
    grep -q '已取消' "$UPGRADE_ROOT/result"
    [ ! -s "$UPGRADE_LOG" ]
    ( menu_snell_manage ) <<< $'7\nyes\nQ' >/dev/null
    [ "$(cat "$UPGRADE_LOG")" = snell_migrate_shadowtls_mode ]
    snell_configure 53000 fixture 127.0.0.1 unshaped
    ( menu_snell_manage ) <<< Q > "$UPGRADE_ROOT/result"
    grep -Fq '修改 ShadowTLS' "$UPGRADE_ROOT/result"
    grep -Fq '关闭 ShadowTLS' "$UPGRADE_ROOT/result"
    if grep -Eq '启用 ShadowTLS|直连模式管理' "$UPGRADE_ROOT/result"; then return 1; fi
    if grep -Fq '启用 Snell 加密' "$UPGRADE_ROOT/result"; then return 1; fi
}

setup_snell_direct_fixture() {
    setup_snell_mode_fixture "direct-$1"
    rm -f "$SHADOW_UNIT"
    snell_configure 443 fixture auto default
    printf '# preserved\n' >> "$SNELL_CONF"
    state_set_fields snell shadowtls_enabled=0 shadowtls_backend_port= snell_mode=default snell_mode_before_shadowtls=
    cp "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
    cp "$STATE_FILE" "$UPGRADE_ROOT/original-state"
}

test_snell_direct_round_trip() {
    setup_snell_direct_fixture switch
    local output
    _PD_WRITE_TEST_MODE=0 write_worker_operation_allowed snell_switch_direct_mode
    snell_switch_direct_mode default default >/dev/null
    [ ! -s "$UPGRADE_LOG" ]
    output=$(snell_switch_direct_mode default unshaped)
    grep -Fq 'Surge 选择 unshaped' <<< "$output"
    sed 's/^mode = default$/mode = unshaped/' "$UPGRADE_ROOT/original-conf" > "$UPGRADE_ROOT/expected"
    cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/expected"
    [ "$(state_get snell snell_mode)" = unshaped ]
    output=$(show_config_only snell)
    [ "$(grep -c 'version=6, mode=unshaped' <<< "$output")" = 2 ]
    snell_switch_direct_mode unshaped default >/dev/null
    cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
    cmp -s "$STATE_FILE" "$UPGRADE_ROOT/original-state"
    [ "$(grep -Fxc 'restart snell' "$UPGRADE_LOG")" = 2 ]
    if grep -Ev '^(is-active --quiet snell|verify 443 snell|restart snell)$' "$UPGRADE_LOG" >/dev/null; then return 1; fi
}

test_snell_direct_guards() {
    setup_snell_direct_fixture guards
    if snell_switch_direct_mode default unsafe-raw >/dev/null 2>&1; then return 1; fi
    if snell_switch_direct_mode unshaped default >/dev/null 2>&1; then return 1; fi
    for major in 4 5; do
        state_set snell snell_major "$major"
        if snell_switch_direct_mode default unshaped >/dev/null 2>&1; then return 1; fi
    done
    state_set_fields snell snell_major=6 shadowtls_enabled=1
    if snell_switch_direct_mode default unshaped >/dev/null 2>&1; then return 1; fi
    state_set snell shadowtls_enabled 0
    : > "$SHADOW_UNIT"
    if snell_switch_direct_mode default unshaped >/dev/null 2>&1; then return 1; fi
    rm -f "$SHADOW_UNIT"
    cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
    echo 'mode = default' >> "$SNELL_CONF"
    if snell_switch_direct_mode default unshaped >/dev/null 2>&1; then return 1; fi
    [ "$(grep -c '^mode = default' "$SNELL_CONF")" = 2 ]
    if grep -q '^restart ' "$UPGRADE_LOG"; then return 1; fi
}

test_snell_direct_rollback() {
    local failure rc
    for failure in restart ipv6 state; do
        (
            setup_snell_direct_fixture "rollback-$failure"
            case "$failure" in
                restart)
                    systemctl() {
                        echo "$*" >> "$UPGRADE_LOG"
                        [ "$1" != restart ] || [ "$(snell_current_mode)" = default ]
                    } ;;
                ipv6) FAIL_IPV6=1 ;;
                state) state_set_fields() { return 1; } ;;
            esac
            set +e
            ( set -e; snell_switch_direct_mode default unshaped ) > "$UPGRADE_ROOT/result" 2>&1
            rc=$?
            set -e
            [ "$rc" -ne 0 ]
            grep -Fq '已恢复 default 模式' "$UPGRADE_ROOT/result"
            [ "$(grep -Fxc 'restart snell' "$UPGRADE_LOG")" = 2 ]
            if grep -Eq 'shadowtls|hysteria|xray' "$UPGRADE_LOG"; then return 1; fi
            cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
            cmp -s "$STATE_FILE" "$UPGRADE_ROOT/original-state"
        )
    done
}

test_snell_direct_stopped_and_failed_restore() {
    setup_snell_direct_fixture stopped
    systemctl() { echo "$*" >> "$UPGRADE_LOG"; return 1; }
    if snell_switch_direct_mode default unshaped >/dev/null 2>&1; then return 1; fi
    [ "$(cat "$UPGRADE_LOG")" = 'is-active --quiet snell' ]
    cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
    systemctl() { [ "$1" != restart ]; }
    if snell_switch_direct_mode default unshaped > "$UPGRADE_ROOT/result" 2>&1; then return 1; fi
    grep -Fq '回滚未能确认成功' "$UPGRADE_ROOT/result"
    cleanup_tmpfiles_from 0
    cmp -s "$BASE_DIR"/.recovery-*/original "$UPGRADE_ROOT/original-conf"
    cmp -s "$SNELL_CONF" "$UPGRADE_ROOT/original-conf"
    cmp -s "$STATE_FILE" "$UPGRADE_ROOT/original-state"
}

test_snell_direct_menu() {
    setup_snell_direct_fixture menu
    systemctl() { echo active; }
    menu_pause() { :; }
    run_write_locked() { echo "$*" >> "$UPGRADE_LOG"; }
    ( menu_snell_manage ) <<< $'2\nB\n2\n1\n2\n2\n\nQ' > "$UPGRADE_ROOT/result"
    grep -Fq '启用 ShadowTLS' "$UPGRADE_ROOT/result"
    if grep -Eq '修改 ShadowTLS|关闭 ShadowTLS' "$UPGRADE_ROOT/result"; then return 1; fi
    grep -Fq '[2] Snell v6 直连模式管理' "$UPGRADE_ROOT/result"
    grep -Fq '无需重启' "$UPGRADE_ROOT/result"
    grep -Fq '已取消' "$UPGRADE_ROOT/result"
    if menu_snell_direct_mode default <<< 2 >/dev/null; then return 1; fi
    [ ! -s "$UPGRADE_LOG" ]
    ( menu_snell_manage ) <<< $'2\n2\nyes\nQ' >/dev/null
    [ "$(cat "$UPGRADE_LOG")" = 'snell_switch_direct_mode default unshaped' ]
    state_set snell snell_major 5
    ( menu_snell_manage ) <<< Q > "$UPGRADE_ROOT/result"
    if grep -Fq '直连模式管理' "$UPGRADE_ROOT/result"; then return 1; fi
}

test_repeat_install_preserves_mode() {
    setup_upgrade_fixture repeat
    snell_disable_shadowtls() { echo disable >> "$UPGRADE_LOG"; }
    snell_enable_shadowtls() { echo enable >> "$UPGRADE_LOG"; }
    upgrade_protocol() { echo upgrade >> "$UPGRADE_LOG"; }
    PD_OPT_SNELL_MODE=standard
    install_protocol snell >/dev/null
    install_protocol hy2 >/dev/null
    install_protocol vless >/dev/null
    [ ! -s "$UPGRADE_LOG" ]
    PD_SNELL_MODE=standard install_protocol snell >/dev/null
    [ "$(cat "$UPGRADE_LOG")" = disable ]
    rm "$SYSTEMD_DIR/shadowtls-snell.service"
    PD_SNELL_MODE=shadowtls install_protocol snell >/dev/null
    grep -Fxq enable "$UPGRADE_LOG"
}

test_update_history_bounds_and_ownership() {
    setup_upgrade_fixture history
    local file="$BASE_DIR/update-history" i
    echo foreign > "$file"
    record_update hy2 v1.0.0 v1.0.1 >/dev/null
    [ "$(cat "$file")" = foreign ]
    rm "$file"
    { echo '# PD-proxy update history'; for ((i=0; i<50; i++)); do
        echo "2026-01-01T00:00:00Z snell 6.0.$i 6.0.$((i+1))"
    done; } > "$file"
    record_update hy2 v1.0.0 v1.0.1
    [ "$(wc -l < "$file")" -eq 51 ]
    show_update_history 1 | grep -Fq 'hy2  v1.0.0 → v1.0.1'
    [ "$(show_update_history | wc -l)" -eq 50 ]
}

test_unknown_resource_protection() {
    local guarded="$TEST_ROOT/foreign-vless"
    pdir() { echo "$guarded"; }
    pbin() { echo "$guarded/xray"; }
    psvc() { echo xray; }
    mkdir -p "$guarded"
    printf foreign > "$guarded/keep"
    if assert_install_target_available vless >/dev/null 2>&1; then return 1; fi
    [ "$(cat "$guarded/keep")" = foreign ]
}

test_state_symlink_rejected() {
    local victim="$TEST_ROOT/victim" link="$TEST_ROOT/state-link"
    printf keep > "$victim"
    ln -s "$victim" "$link"
    STATE_FILE="$link"
    if state_set vless status installed >/dev/null 2>&1; then return 1; fi
    [ "$(cat "$victim")" = keep ]
}

test_lock_symlink_rejected() {
    local real="$TEST_ROOT/real-lock-dir" link="$TEST_ROOT/link-lock-dir"
    mkdir -p "$real"; ln -s "$real" "$link"
    flock() { return 0; }
    if ( LOCK_FILE="$link/pd.lock"; write_lock_acquire ) >/dev/null 2>&1; then return 1; fi
    [ -L "$link" ]
}

test_run_write_locked_isolates_errexit_and_releases() {
    local marker="$TEST_ROOT/locked-after-false" releases="$TEST_ROOT/lock-releases" worker_pid="$TEST_ROOT/locked-worker-pid"
    local nested_pid="$TEST_ROOT/locked-nested-pid" stdout_file="$TEST_ROOT/locked-stdout" stderr_file="$TEST_ROOT/locked-stderr"
    local rc e_was_preserved parent_pid=$$ expected_sni=worker-state.example.com
    write_lock_acquire() { _PD_LOCK_DEPTH=1; }
    write_lock_release() { _PD_LOCK_DEPTH=0; printf 'released\n' >> "$releases"; }
    locked_failure() {
        local marker="$1" worker_pid="$2"
        printf '%s\n' "$$" > "$worker_pid"
        false
        : > "$marker"
    }
    locked_stdio_failure() {
        local marker="$1" input
        IFS= read -r input
        printf 'stdout:%s\n' "$input"
        printf 'stderr:%s\n' "$input" >&2
        false
        : > "$marker"
    }
    locked_nested_check() {
        local marker="$1" nested_pid="$2" expected_sni="$3" nested_rc
        nested_failure() {
            local marker="$1" nested_pid="$2"
            printf '%s\n' "$$" > "$nested_pid"
            false
            : > "$marker"
        }
        [ "$PD_OPT_VLESS_SNI" = "$expected_sni" ]
        if run_write_locked nested_failure "$marker" "$nested_pid"; then
            return 90
        else
            nested_rc=$?
        fi
        [ "$nested_rc" -ne 0 ]
        [ ! -e "$marker" ]
    }

    set -e
    if run_write_locked locked_failure "$marker" "$worker_pid"; then
        return 1
    else
        rc=$?
    fi
    [ "$rc" -ne 0 ]
    [[ $- == *e* ]]
    [ ! -e "$marker" ]
    [ "$(cat "$worker_pid")" != "$parent_pid" ]
    [ "$_PD_LOCK_DEPTH" -eq 0 ]

    rc=0
    run_write_locked locked_failure "$marker" "$worker_pid" || rc=$?
    [ "$rc" -ne 0 ]
    [[ $- == *e* ]]
    [ ! -e "$marker" ]
    [ "$_PD_LOCK_DEPTH" -eq 0 ]

    set +e
    run_write_locked locked_stdio_failure "$marker" < <(printf 'input-ok\n') > "$stdout_file" 2> "$stderr_file"
    rc=$?
    [[ $- == *e* ]] && e_was_preserved=0 || e_was_preserved=1
    set -e
    [ "$rc" -ne 0 ]
    [ "$e_was_preserved" -eq 1 ]
    [ ! -e "$marker" ]
    [ "$(cat "$stdout_file")" = "stdout:input-ok" ]
    [ "$(cat "$stderr_file")" = "stderr:input-ok" ]
    [ "$_PD_LOCK_DEPTH" -eq 0 ]

    PD_OPT_VLESS_SNI="$expected_sni"
    run_write_locked locked_nested_check "$marker" "$nested_pid" "$expected_sni"
    [ "$(cat "$nested_pid")" != "$parent_pid" ]
    [ ! -e "$marker" ]
    [ "$_PD_LOCK_DEPTH" -eq 0 ]
    [ "$(wc -l < "$releases" | tr -d ' ')" -eq 4 ]
}

test_run_write_locked_captures_tmp_cleanup_start() {
    local tmp_root="$TEST_ROOT/write-lock-tmp" paths="$TEST_ROOT/write-lock-tmp-paths"
    local trap_snapshot="$TEST_ROOT/write-lock-exit-trap" preserved created_file created_dir rc
    mkdir -p "$tmp_root"
    TMPDIR="$tmp_root"
    export TMPDIR
    _PD_LOCK_DEPTH=0
    write_lock_acquire() { _PD_LOCK_DEPTH=$((_PD_LOCK_DEPTH + 1)); }
    write_lock_release() { _PD_LOCK_DEPTH=$((_PD_LOCK_DEPTH - 1)); }
    locked_make_tmpfiles() {
        local paths="$1" trap_snapshot="$2" f d
        mktemp_pd f
        mktemp_dir_pd d
        printf '%s\n%s\n' "$f" "$d" > "$paths"
        trap -p EXIT > "$trap_snapshot"
    }
    locked_make_tmpfiles_then_fail() {
        local paths="$1" trap_snapshot="$2" f d
        mktemp_pd f
        mktemp_dir_pd d
        printf '%s\n%s\n' "$f" "$d" > "$paths"
        trap -p EXIT > "$trap_snapshot"
        return 23
    }

    mktemp_pd preserved
    run_write_locked locked_make_tmpfiles "$paths" "$trap_snapshot"
    created_file=$(sed -n '1p' "$paths")
    created_dir=$(sed -n '2p' "$paths")
    [ -f "$preserved" ]
    [ ! -e "$created_file" ]
    [ ! -e "$created_dir" ]
    grep -F 'cleanup_tmpfiles_from' "$trap_snapshot" >/dev/null
    if grep -F '$tmp_start' "$trap_snapshot" >/dev/null; then return 1; fi

    set +e
    run_write_locked locked_make_tmpfiles_then_fail "$paths" "$trap_snapshot"
    rc=$?
    set -e
    [ "$rc" -eq 23 ]
    created_file=$(sed -n '1p' "$paths")
    created_dir=$(sed -n '2p' "$paths")
    [ -f "$preserved" ]
    [ ! -e "$created_file" ]
    [ ! -e "$created_dir" ]
    [ "$_PD_LOCK_DEPTH" -eq 0 ]
}

test_run_write_locked_reports_release_failure() {
    local rc e_was_preserved
    LOCK_FILE="$TEST_ROOT/release-failure.lock"
    _PD_LOCK_DEPTH=0
    flock() {
        [ "${1:-}" != -u ] || return 37
        return 0
    }
    locked_success() { return 0; }
    locked_failure_code() { return 23; }
    fd_200_is_closed() { ! { : >&200; } 2>/dev/null; }

    set +e
    run_write_locked locked_success >/dev/null 2>&1
    rc=$?
    [[ $- == *e* ]] && e_was_preserved=0 || e_was_preserved=1
    set -e
    [ "$rc" -eq 37 ]
    [ "$e_was_preserved" -eq 1 ]
    [ "$_PD_LOCK_DEPTH" -eq 0 ]
    fd_200_is_closed

    set +e
    run_write_locked locked_failure_code >/dev/null 2>&1
    rc=$?
    set -e
    [ "$rc" -eq 23 ]
    [ "$_PD_LOCK_DEPTH" -eq 0 ]
    fd_200_is_closed
}

test_ipv6_only_protocol_outputs() {
    systemctl() { [ "${1:-}" = is-active ]; }
    service_port_family_listening() { [ "$(state_get ignored "listen_$4")" = 1 ]; }
    local dir="$TEST_ROOT/ipv6-outputs" ipv6="2001:db8::42"
    local snell_standard snell_shadow hy2_single hy2_hop vless all_output
    mkdir -p "$dir/snell" "$dir/hy2" "$dir/vless" "$dir/systemd"
    vless_check_profile() { :; }
    printf '{}' > "$dir/vless/config.json"
    printf public-key > "$dir/vless/.pubkey"
    printf short-id > "$dir/vless/.shortid"
    printf 'addons.mozilla.org:443' > "$dir/vless/.dest"
    printf tcp > "$dir/vless/.transport"
    printf chrome > "$dir/vless/.fp"

    pdir() { echo "$dir/$1"; }
    output_header() { :; }
    output_footer() { :; }
    gen_qr() { printf 'QR: %s\n' "$1"; }
    state_get() {
        case "$2" in
            port) echo 443 ;;
            listen_ipv4) echo 0 ;;
            listen_ipv6) echo 1 ;;
            hop) echo "${TEST_HY2_HOP:-0}" ;;
            *) echo "" ;;
        esac
    }
    snell_shadowtls_unit_values() {
        [ "${TEST_SNELL_SHADOW:-0}" = 1 ] || return 1
        printf 'tls-secret\ntls.example.com:443\n3\n'
    }

    PUBLIC_HOST=""; IP=""; IP6="$ipv6"
    SYSTEMD_DIR="$dir/systemd"

    snell_standard=$(snell_output 443 snell-secret)
    TEST_SNELL_SHADOW=1
    printf '[Unit]\nDescription=PD-proxy: ShadowTLS\n' > "$SYSTEMD_DIR/shadowtls-snell.service"
    snell_shadow=$(snell_output 444 snell-secret)

    TEST_HY2_HOP=0
    hy2_single=$(hy2_output 8443 hy2-secret)
    TEST_HY2_HOP=3
    hy2_hop=$(hy2_output 9443 hy2-secret)
    vless=$(vless_output 10443 00000000-0000-0000-0000-000000000001)

    all_output=$(printf '%s\n%s\n%s\n%s\n%s\n' \
        "$snell_standard" "$snell_shadow" "$hy2_single" "$hy2_hop" "$vless")

    ! grep -Eq '@:[0-9]' <<< "$all_output"
    ! grep -Eq ',[[:space:]]*,[[:space:]]*[0-9]' <<< "$all_output"
    ! grep -q -- '-IPv6' <<< "$all_output"

    grep -Fq "Proxy = snell, $ipv6, 443, psk=snell-secret, version=5" <<< "$snell_standard"
    grep -Fq "Proxy = snell, $ipv6, 444, psk=snell-secret, version=4" <<< "$snell_shadow"
    grep -Fq "Proxy = hysteria2, $ipv6, 8443, password=hy2-secret" <<< "$hy2_single"
    grep -Fq "QR: hysteria2://hy2-secret@[$ipv6]:8443?" <<< "$hy2_single"
    grep -Fq "Proxy = hysteria2, $ipv6, 9443, password=hy2-secret, sni=www.bing.com, skip-cert-verify=true, port-hopping=9443-9445" <<< "$hy2_hop"
    grep -Fq "QR: hysteria2://hy2-secret@[$ipv6]:9443-9445?" <<< "$hy2_hop"
    grep -Fq "QR: vless://00000000-0000-0000-0000-000000000001@[$ipv6]:10443?" <<< "$vless"
    grep -Fq "vless://00000000-0000-0000-0000-000000000001@[$ipv6]:10443?" <<< "$vless"
}

test_dual_stack_output_is_not_duplicated() {
    systemctl() { [ "${1:-}" = is-active ]; }
    service_port_family_listening() { [ "$(state_get ignored "listen_$4")" = 1 ]; }
    local output
    state_get() {
        case "$2" in
            port) echo 443 ;; listen_ipv4|listen_ipv6) echo 1 ;; *) echo 0 ;; esac
    }
    # 真实二维码是图形，模拟时不能再输出一行可导入的原始链接。
    output_header() { :; }; output_footer() { :; }; gen_qr() { echo "QR: $1"; }
    PUBLIC_HOST=""; IP=203.0.113.10; IP6=2001:db8::10
    output=$(hy2_output 443 fixture)
    [ "$(grep -c '^QR: hysteria2://' <<< "$output")" -eq 1 ]
    [ "$(grep -c '^Proxy = hysteria2, 203\.0\.113\.10, 443' <<< "$output")" -eq 1 ]
    [ "$(grep -c '^Proxy-IPv6 = hysteria2, 2001:db8::10, 443' <<< "$output")" -eq 1 ]
    [ "$(grep -c '^hysteria2://fixture@203\.0\.113\.10:443' <<< "$output")" -eq 1 ]
    [ "$(grep -c '^hysteria2://fixture@\[2001:db8::10\]:443' <<< "$output")" -eq 1 ]
}

test_uninstall_failure_exit_is_preserved() {
    local script="$TEST_ROOT/uninstall-cli.sh" output rc
    awk '
        /^check_root\(\) \{/ {
            print "check_root() { :; }"
            skip=1
            next
        }
        /^detect_os\(\) \{/ {
            print "detect_os() { :; }"
            skip=1
            next
        }
        /^run_write_locked\(\) \{/ {
            print "run_write_locked() { return 23; }"
            skip=1
            next
        }
        skip {
            if ($0 == "}") skip=0
            next
        }
        { print }
    ' "$TEST_SCRIPT" > "$script"
    chmod +x "$script"
    set +e
    output=$(PD_TEST_MODE=0 "$script" --uninstall vless 2>&1)
    rc=$?
    set -e
    [ "$rc" -eq 23 ]
    [ -z "$output" ]
}

test_ip_https_consensus_and_overrides() {
    local calls="$TEST_ROOT/ip-calls" output rc
    curl_https() {
        printf '%s\n' "$*" >> "$calls"
        case "$*" in *ifconfig.me*) echo 203.0.113.10 ;; *api.ipify.org*) echo 203.0.113.10 ;; *) echo 198.51.100.9 ;; esac
    }
    set +e
    output=$(fetch_public_ip 4 valid_ipv4 2>/dev/null)
    rc=$?
    set -e
    [ "$rc" -ne 0 ]
    [ -z "$output" ]
    ! grep -Ev -- 'https://' "$calls" | grep -q .
    PD_PUBLIC_HOST=proxy.example.com PD_PUBLIC_IPV4=203.0.113.7 PD_PUBLIC_IPV6=2001:db8::7 get_ip
    [ "$PUBLIC_HOST" = proxy.example.com ]
    [ "$IP" = 203.0.113.7 ]
    [ "$IP6" = 2001:db8::7 ]
}

test_hostname_single_stack_detection() {
    local family calls="$TEST_ROOT/host-probes"
    unset PD_PUBLIC_IPV4 PD_PUBLIC_IPV6 PD_PUBLIC_HOST
    systemctl() { return 0; }
    state_get() { echo 443; }
    service_port_family_listening() { [ "$family" = dual ] || [ "$4" = "$family" ]; }
    fetch_public_ip() {
        echo "$1" >> "$calls"
        if [ "$1" = 4 ]; then echo 203.0.113.5; else echo 2001:db8::5; fi
    }
    family=ipv4
    PD_PUBLIC_HOST=node.example.com get_ip
    output_hosts snell
    [ "$OUTPUT_HOST4" = 203.0.113.5 ] && [ -z "$OUTPUT_HOST6" ] || return 1
    output_hosts snell
    [ "$(cat "$calls")" = 4 ]
    family=ipv6
    PD_PUBLIC_HOST=node.example.com get_ip
    output_hosts vless
    [ -z "$OUTPUT_HOST4" ] && [ "$OUTPUT_HOST6" = '[2001:db8::5]' ] || return 1
    family=dual
    output_hosts vless
    [ "$OUTPUT_HOST4" = node.example.com ]
    [ "$(cat "$calls")" = $'4\n6' ]
}

test_invalid_ipv6_edges() {
    local ip
    for ip in :: ::1 2001:db8:: 1:2:3:4:5:6:7:8 1:2:3:4:5:6:7::; do
        valid_ipv6 "$ip"
    done
    for ip in :1:2:3:4:5:6:7:8 1:2:3:4:5:6:7:8: :1::2 1::2: ::1:: 1:2:3:4:5:6:7:8:: :::; do
        if valid_ipv6 "$ip"; then return 1; fi
    done
    curl_https() { echo 2001:db8::1; return 18; }
    if fetch_public_ip 6 valid_ipv6 >/dev/null; then return 1; fi
}

test_export_preserves_previous_on_failure() {
    local BASE_DIR="$TEST_ROOT/export-failure" ALL_PROTOS="snell hy2"
    mkdir -p "$BASE_DIR"
    echo previous > "$BASE_DIR/export.conf"
    detect_os() { :; }; detect_arch() { :; }; get_ip() { :; }
    pkey() { echo "$1"; }; pname() { echo "$1"; }; state_installed() { return 0; }
    show_config_only() { [ "$1" != snell ]; }
    if run_export >/dev/null 2>&1; then return 1; fi
    [ "$(cat "$BASE_DIR/export.conf")" = previous ]
    [ -z "$(find "$BASE_DIR" -name '.export.*')" ]
}

test_no_unknown_endpoint_output() {
    IP=""; IP6=""; PUBLIC_HOST=""
    state_get() { echo 1; }
    if output_hosts vless >/dev/null 2>&1; then return 1; fi
}

test_cli_arity_is_exit_2() {
    local rc output
    set +e
    output=$(PD_TEST_MODE=0 "$TEST_SCRIPT" --install vless extra 2>&1)
    rc=$?
    set -e
    [ "$rc" -eq 2 ]
    grep -q '不接受\|需要且只接受' <<< "$output"
}

test_listen_family_respects_bindv6only() {
    has_ipv6() { return 0; }
    bindv6only_value() { echo 1; }
    unset PD_LISTEN_FAMILY
    prepare_listen_family
    [ "$PD_EFFECTIVE_LISTEN_FAMILY" = ipv4 ]
    [ "$PD_LISTEN_HOST" = 0.0.0.0 ]
    PD_LISTEN_FAMILY=dual prepare_listen_family >/dev/null
    [ "$PD_EFFECTIVE_LISTEN_FAMILY" = dual ]
    [ "$PD_LISTEN_HOST" = :: ]
}

test_service_listener_uses_ss_family_filters() {
    local TEST_SS4="" TEST_SS6="" TEST_BINDONLY=1 rc
    systemctl() {
        [ "${1:-}" = show ] || return 1
        echo 4242
    }
    bindv6only_value() { echo "$TEST_BINDONLY"; }
    bindv6only_confirmed_value() { echo "$TEST_BINDONLY"; }
    ss() {
        case " $* " in
            *' -4 '*) [ -z "$TEST_SS4" ] || printf '%s\n' "$TEST_SS4" ;;
            *' -6 '*) [ -z "$TEST_SS6" ] || printf '%s\n' "$TEST_SS6" ;;
            *) return 1 ;;
        esac
    }
    family_is() {
        local expected="$1" family="$2" got
        set +e
        service_port_family_listening 443 tcp demo "$family"
        got=$?
        set -e
        if [ "$expected" = yes ]; then
            [ "$got" -eq 0 ]
        else
            [ "$got" -ne 0 ]
        fi
    }

    TEST_SS4='LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:(("demo",pid=4242,fd=3))'
    TEST_SS6=""; TEST_BINDONLY=1
    family_is yes ipv4
    family_is no ipv6

    TEST_SS4=""
    TEST_SS6='LISTEN 0 128 [::]:443 [::]:* users:(("demo",pid=4242,fd=3))'
    TEST_BINDONLY=1
    family_is no ipv4
    family_is yes ipv6
    TEST_BINDONLY=0
    family_is no ipv4
    family_is yes ipv6

    TEST_SS6='LISTEN 0 128 *:443 *:* users:(("demo",pid=4242,fd=3))'
    family_is no ipv4
    family_is yes ipv6

    TEST_SS6='LISTEN 0 128 [2001:db8::1]:443 [::]:* users:(("demo",pid=4242,fd=3))'
    family_is no ipv4
    family_is yes ipv6

    TEST_SS4='LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:(("demo",pid=4242,fd=3))'
    TEST_SS6='LISTEN 0 128 [::]:443 [::]:* users:(("demo",pid=4242,fd=3))'
    TEST_BINDONLY=1
    family_is yes ipv4
    family_is yes ipv6
}

test_dual_socket_evidence() {
    local row detail rc svc proto
    systemctl() { echo 4242; }
    ss() {
        [[ " $* " == *" $expected_flag "* ]] || return 1
        case " $* " in
            *' -4 '*) return 0 ;;
            *' -6 '*'-e '*) [ "$detail" != unavailable ] || return 1; echo "$detail" ;;
            *' -6 '*) echo "$row" ;;
            *) return 1 ;;
        esac
    }
    local expected_flag
    for svc in xray snell hysteria2; do
        proto=tcp; expected_flag=-ltnp
        row='LISTEN 0 4096 *:443 *:* users:(("demo",pid=4242,fd=3))'
        if [ "$svc" = hysteria2 ]; then
            proto=udp; expected_flag=-lunp
            row='UNCONN 0 0 *:443 *:* users:(("hysteria",pid=4242,fd=4))'
        fi
        detail="$row ino:123 sk:45 v6only:0"
        [ "$(service_port_family_probe 443 "$proto" "$svc" ipv4)" = 1 ]
        [ "$(service_port_family_probe 443 "$proto" "$svc" ipv6)" = 1 ]
        PD_EFFECTIVE_LISTEN_FAMILY=dual verify_and_record_listen_families demo 443 "$proto" "$svc" verify_only
        detail="${row/\*:443/[::]:443} v6only:1"
        [ "$(service_port_family_probe 443 "$proto" "$svc" ipv4)" = 0 ]
        if PD_EFFECTIVE_LISTEN_FAMILY=dual verify_and_record_listen_families demo 443 "$proto" "$svc" verify_only 2>/dev/null; then return 1; fi
        for detail in "$row" unavailable "${row/4242/42421} v6only:0" "${row/:443/:1443} v6only:0" \
            "$row v6only:0 v6only:1" "$row v6only:0"$'\n'"$row v6only:1"; do
            rc=0
            service_port_family_probe 443 "$proto" "$svc" ipv4 >/dev/null || rc=$?
            [ "$rc" = 2 ]
        done
    done
    detail="$row v6only:0"
    rc=0
    service_port_family_probe 443 udp snell ipv4 >/dev/null || rc=$?
    [ "$rc" = 2 ]
}

test_hy2_listen_config() {
    local dir="$TEST_ROOT/hy2-listen" family expected PD_OPT_HY2_HOP_RANGE="" PD_OPT_HY2_HOP=0
    mkdir -p "$dir"
    pdir() { echo "$dir"; }
    check_nftables() { return 0; }
    ss() { :; }
    openssl() { touch "$dir/cert.crt" "$dir/cert.key"; }
    has_ipv6() { return 0; }
    bindv6only_value() { echo 0; }
    for family in ipv4 ipv6 dual auto; do
        PD_LISTEN_FAMILY="$family" prepare_listen_family
        case "$family" in
            ipv4) expected=0.0.0.0:443 ;;
            ipv6) expected='[::]:443' ;;
            *) expected=:443 ;;
        esac
        for PD_OPT_HY2_HOP in 0 3; do
            hy2_configure 443 demo >/dev/null
            grep -Fxq "listen: \"$expected\"" "$dir/config.yaml"
        done
    done
}

test_verified_families_are_recorded_and_enforced() {
    local recorded="$TEST_ROOT/family-state"
    service_port_family_probe() { echo 1; }
    state_set() { printf '%s=%s\n' "$2" "$3" >> "$recorded"; }
    PD_EFFECTIVE_LISTEN_FAMILY=dual
    verify_and_record_listen_families vless 443 tcp xray || return 1
    grep -q '^listen_ipv4=1$' "$recorded" || { sed -n '1,20p' "$recorded" >&2; return 1; }
    grep -q '^listen_ipv6=1$' "$recorded" || { sed -n '1,20p' "$recorded" >&2; return 1; }
    return 0
}

test_doctor_checks_each_owned_iptables_family() {
    local TEST_OWNED=iptables4,iptables6 TEST_IP4_RC=0 TEST_IP6_RC=1 status message
    state_get() {
        case "$2" in
            fw_backend) echo iptables ;;
            fw_spec) echo 443 ;;
            fw_proto) echo tcp ;;
            fw_owned) echo "$TEST_OWNED" ;;
        esac
    }
    command() {
        if [ "${1:-}" = -v ]; then
            case "${2:-}" in iptables|ip6tables) return 0 ;; esac
        fi
        builtin command "$@"
    }
    iptables() { return "$TEST_IP4_RC"; }
    ip6tables() { return "$TEST_IP6_RC"; }
    doctor_add() { status="$2"; message="$3"; }

    doctor_firewall vless
    [ "$status" = fail ]
    grep -q 'iptables6' <<< "$message"

    TEST_OWNED=iptables4
    TEST_IP4_RC=0
    TEST_IP6_RC=1
    status=""; message=""
    doctor_firewall vless
    [ "$status" = ok ]

    TEST_OWNED=""
    TEST_IP4_RC=0
    status=""; message=""
    doctor_firewall vless
    [ "$status" = ok ]
    grep -q 'legacy-ipv4' <<< "$message"
}

test_doctor_confirmed_family_drift_fails_json() {
    local dir="$TEST_ROOT/doctor-drift" output rc
    local ALL_PROTOS=vless
    TEST_DOCTOR_DIR="$dir"
    mkdir -p "$dir" "$SYSTEMD_DIR"
    printf '#!/bin/sh\n' > "$dir/xray"
    chmod +x "$dir/xray"
    printf '[Unit]\nDescription=PD-proxy: VLESS\n' > "$SYSTEMD_DIR/xray.service"

    id() { [ "${1:-}" = -u ] && echo 0 || return 1; }
    uname() { [ "${1:-}" = -m ] && echo x86_64 || command uname "$@"; }
    systemctl() {
        case "${1:-}" in
            is-active) return 0 ;;
            is-system-running) echo running ;;
            show) echo 4242 ;;
            *) return 1 ;;
        esac
    }
    state_installed() { [ "$1" = vless ]; }
    state_get() {
        case "$2" in
            port) echo 443 ;;
            listen_ipv4) echo 0 ;;
            listen_ipv6) echo 1 ;;
        esac
    }
    pkey() { echo vless; }
    psvc() { echo xray; }
    pdir() { echo "$TEST_DOCTOR_DIR"; }
    pbin() { echo "$TEST_DOCTOR_DIR/xray"; }
    doctor_protocol_extra() { :; }
    unit_is_pd_owned() { return 0; }
    service_port_listening() { return 0; }
    ss() {
        case " $* " in
            *' -4 '*) printf '%s\n' 'LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:(("xray",pid=4242,fd=3))' ;;
            *' -6 '*) : ;;
            *) return 1 ;;
        esac
    }
    doctor_firewall() { doctor_add vless.firewall warn "mock firewall"; }
    get_ip() { IP=203.0.113.1; IP6=""; PUBLIC_HOST=""; }

    set +e
    output=$(doctor_run 1)
    rc=$?
    set -e
    [ "$rc" -ne 0 ]
    grep -q '"ok":false' <<< "$output"
    grep -q '"id":"vless.family","status":"fail"' <<< "$output"
}

test_doctor_ipv6_wildcard_ipv4_is_unknown() {
    local dir="$TEST_ROOT/doctor-wildcard" family_status="" family_message=""
    local bindonly_read="$TEST_ROOT/doctor-wildcard-bindonly-read"
    TEST_DOCTOR_DIR="$dir"
    mkdir -p "$dir" "$SYSTEMD_DIR"
    printf '#!/bin/sh\n' > "$dir/xray"
    chmod +x "$dir/xray"
    printf '[Unit]\nDescription=PD-proxy: VLESS\n' > "$SYSTEMD_DIR/xray.service"

    id() { [ "${1:-}" = -u ] && echo 0 || return 1; }
    systemctl() {
        case "${1:-}" in
            is-active) return 0 ;;
            show) echo 4242 ;;
            *) return 1 ;;
        esac
    }
    state_installed() { return 0; }
    state_get() {
        case "$2" in
            port) echo 443 ;;
            listen_ipv4|listen_ipv6) echo 1 ;;
        esac
    }
    pkey() { echo vless; }
    psvc() { echo xray; }
    pdir() { echo "$TEST_DOCTOR_DIR"; }
    pbin() { echo "$TEST_DOCTOR_DIR/xray"; }
    doctor_protocol_extra() { :; }
    unit_is_pd_owned() { return 0; }
    service_port_listening() { return 0; }
    ss() {
        case " $* " in
            *' -4 '*) : ;;
            *' -6 '*) printf '%s\n' 'LISTEN 0 128 [::]:443 [::]:* users:(("xray",pid=4242,fd=3))' ;;
            *) return 1 ;;
        esac
    }
    bindv6only_confirmed_value() { : > "$bindonly_read"; echo 1; }
    doctor_firewall() { :; }
    doctor_add() {
        if [ "$1" = vless.family ]; then
            family_status=$2
            family_message=$3
        fi
    }

    doctor_protocol vless
    [ "$family_status" = warn ]
    grep -q '无法可靠确认' <<< "$family_message"
    [ ! -e "$bindonly_read" ]
}

test_doctor_unconfirmed_family_probe_warns() {
    local dir="$TEST_ROOT/doctor-unconfirmed" family_status="" family_message=""
    TEST_DOCTOR_DIR="$dir"
    mkdir -p "$dir" "$SYSTEMD_DIR"
    printf '#!/bin/sh\n' > "$dir/xray"
    chmod +x "$dir/xray"
    printf '[Unit]\nDescription=PD-proxy: VLESS\n' > "$SYSTEMD_DIR/xray.service"

    id() { [ "${1:-}" = -u ] && echo 0 || return 1; }
    systemctl() { [ "${1:-}" = is-active ]; }
    state_installed() { return 0; }
    state_get() {
        case "$2" in
            port) echo 443 ;;
            listen_ipv4) echo 1 ;;
            listen_ipv6) echo 0 ;;
        esac
    }
    pkey() { echo vless; }
    psvc() { echo xray; }
    pdir() { echo "$TEST_DOCTOR_DIR"; }
    pbin() { echo "$TEST_DOCTOR_DIR/xray"; }
    doctor_protocol_extra() { :; }
    unit_is_pd_owned() { return 0; }
    service_port_listening() { return 0; }
    service_port_family_probe() { return 2; }
    doctor_firewall() { :; }
    doctor_add() {
        if [ "$1" = vless.family ]; then
            family_status=$2
            family_message=$3
        fi
    }

    doctor_protocol vless
    [ "$family_status" = warn ]
    grep -q '无法可靠确认' <<< "$family_message"
}

test_shadowtls_log_reads_both_units() {
    local calls="$TEST_ROOT/journal-calls"
    pkey() { echo snell; }; psvc() { echo snell; }
    state_installed() { return 0; }
    mkdir -p "$SYSTEMD_DIR"
    printf '[Unit]\nDescription=PD-proxy: ShadowTLS\n' > "$SYSTEMD_DIR/shadowtls-snell.service"
    journalctl() { printf '%s\n' "$*" > "$calls"; }
    show_log snell
    grep -q -- '-u snell -u shadowtls-snell' "$calls"
}

test_stop_service_failure_paths() {
    local output rc TEST_STOP_FAIL="" TEST_ACTIVE_SERVICE="" TEST_CLEAR_FAIL=0
    mkdir -p "$SYSTEMD_DIR"
    printf '[Unit]\nDescription=PD-proxy: ShadowTLS\n' > "$SYSTEMD_DIR/shadowtls-snell.service"
    pkey() { echo "$1"; }
    psvc() { [ "$1" = hy2 ] && echo hysteria2 || echo "$1"; }
    pname() { [ "$1" = snell ] && echo Snell || echo Hysteria2; }
    state_installed() { return 0; }
    clear_hy2_hop_rules() { [ "$TEST_CLEAR_FAIL" -eq 0 ]; }
    systemctl() {
        case "${1:-}" in
            stop) [ "${2:-}" != "$TEST_STOP_FAIL" ] ;;
            is-active) [ "${3:-}" = "$TEST_ACTIVE_SERVICE" ] ;;
            *) return 0 ;;
        esac
    }
    assert_stop_failure() {
        local proto="$1" success="$2"
        set +e
        output=$(stop_service "$proto" 2>&1)
        rc=$?
        set -e
        [ "$rc" -ne 0 ]
        ! grep -Fq "$success" <<< "$output"
    }

    TEST_STOP_FAIL=shadowtls-snell
    assert_stop_failure snell 'Snell 已停止'
    TEST_STOP_FAIL=snell
    assert_stop_failure snell 'Snell 已停止'
    TEST_STOP_FAIL=""; TEST_ACTIVE_SERVICE=snell
    assert_stop_failure snell 'Snell 已停止'
    TEST_ACTIVE_SERVICE=""; TEST_CLEAR_FAIL=1
    assert_stop_failure hy2 'Hysteria2 已停止'
}

test_start_service_failure_paths() {
    local output rc calls="$TEST_ROOT/start-service-calls"
    local TEST_SETUP_FAIL=0 TEST_HOP_FAIL=0 TEST_PORT_FAIL=0 TEST_STACK_FAIL=0 TEST_FAMILY_FAIL=0
    mkdir -p "$SYSTEMD_DIR"
    printf '[Unit]\nDescription=PD-proxy: ShadowTLS\n' > "$SYSTEMD_DIR/shadowtls-snell.service"
    pkey() { echo "$1"; }
    psvc() { [ "$1" = hy2 ] && echo hysteria2 || echo "$1"; }
    pname() { case "$1" in snell) echo Snell ;; hy2) echo Hysteria2 ;; *) echo VLESS ;; esac; }
    pdir() { echo "$TEST_ROOT/$1"; }
    state_installed() { return 0; }
    state_get() {
        case "$2" in
            port) [ "$1" = snell ] && echo 443 || echo 30000 ;;
            hop) [ "$1" = hy2 ] && echo 3 || echo 0 ;;
            listen_family) echo auto ;;
        esac
    }
    conf_value() { echo 127.0.0.1:53000; }
    systemctl() { [ "${1:-}" = start ]; }
    hy2_hop_preflight() { :; }
    setup_hy2_hop_rules() { printf 'setup\n' >> "$calls"; [ "$TEST_SETUP_FAIL" -eq 0 ]; }
    verify_hy2_hop() { printf 'hop\n' >> "$calls"; [ "$TEST_HOP_FAIL" -eq 0 ]; }
    verify_port() { printf 'port %s %s %s\n' "$1" "$2" "$3" >> "$calls"; [ "$TEST_PORT_FAIL" -eq 0 ]; }
    verify_shadowtls_stack() { printf 'stack %s %s\n' "$1" "$2" >> "$calls"; [ "$TEST_STACK_FAIL" -eq 0 ]; }
    verify_and_record_listen_families() { printf 'family\n' >> "$calls"; [ "$TEST_FAMILY_FAIL" -eq 0 ]; }
    assert_start_failure() {
        local proto="$1" success="$2"
        set +e
        output=$(start_service "$proto" 2>&1)
        rc=$?
        set -e
        [ "$rc" -ne 0 ]
        ! grep -Fq "$success" <<< "$output"
    }

    TEST_SETUP_FAIL=1
    assert_start_failure hy2 'Hysteria2 已启动'
    ! grep -q '^hop$' "$calls"
    : > "$calls"; TEST_SETUP_FAIL=0; TEST_HOP_FAIL=1
    assert_start_failure hy2 'Hysteria2 已启动'
    grep -q '^hop$' "$calls"
    : > "$calls"; TEST_HOP_FAIL=0; TEST_STACK_FAIL=1
    assert_start_failure snell 'Snell 已启动'
    grep -q '^stack 443 53000$' "$calls"
    : > "$calls"; TEST_STACK_FAIL=0; TEST_PORT_FAIL=1
    assert_start_failure vless 'VLESS 已启动'
    grep -q '^port 30000 vless tcp$' "$calls"
    : > "$calls"; TEST_PORT_FAIL=0; TEST_FAMILY_FAIL=1
    assert_start_failure vless 'VLESS 已启动'
    grep -q '^family$' "$calls"
}

test_restart_service_failure_paths() {
    local output rc calls="$TEST_ROOT/restart-service-calls" repair="$TEST_ROOT/restart-repair-called"
    local TEST_SETUP_FAIL=0 TEST_HOP_FAIL=0 TEST_STACK_FAIL=0 TEST_FAMILY_FAIL=0
    mkdir -p "$SYSTEMD_DIR"
    printf '[Unit]\nDescription=PD-proxy: ShadowTLS\n' > "$SYSTEMD_DIR/shadowtls-snell.service"
    pkey() { echo "$1"; }
    psvc() { [ "$1" = hy2 ] && echo hysteria2 || echo "$1"; }
    pname() { case "$1" in snell) echo Snell ;; hy2) echo Hysteria2 ;; *) echo VLESS ;; esac; }
    pdir() { echo "$TEST_ROOT/$1"; }
    state_installed() { return 0; }
    state_get() {
        case "$2" in
            port) [ "$1" = snell ] && echo 443 || echo 30000 ;;
            hop) [ "$1" = hy2 ] && echo 3 || echo 0 ;;
            listen_family) echo auto ;;
        esac
    }
    conf_value() { echo 127.0.0.1:53000; }
    systemctl() { [ "${1:-}" = restart ]; }
    hy2_hop_preflight() { :; }
    setup_hy2_hop_rules() { printf 'setup\n' >> "$calls"; [ "$TEST_SETUP_FAIL" -eq 0 ]; }
    verify_hy2_hop() { printf 'hop\n' >> "$calls"; [ "$TEST_HOP_FAIL" -eq 0 ]; }
    verify_port() { return 0; }
    verify_shadowtls_stack() { printf 'stack %s %s\n' "$1" "$2" >> "$calls"; [ "$TEST_STACK_FAIL" -eq 0 ]; }
    verify_and_record_listen_families() { printf 'family\n' >> "$calls"; [ "$TEST_FAMILY_FAIL" -eq 0 ]; }
    repair_snell_ipv6() { : > "$repair"; }
    repair_vless_ipv6() { : > "$repair"; }
    assert_restart_failure() {
        local proto="$1" success="$2"
        set +e
        output=$(restart_service "$proto" 2>&1)
        rc=$?
        set -e
        [ "$rc" -ne 0 ]
        ! grep -Fq "$success" <<< "$output"
    }

    TEST_SETUP_FAIL=1
    assert_restart_failure hy2 'Hysteria2 已重启'
    ! grep -q '^hop$' "$calls"
    : > "$calls"; TEST_SETUP_FAIL=0; TEST_HOP_FAIL=1
    assert_restart_failure hy2 'Hysteria2 已重启'
    grep -q '^hop$' "$calls"
    : > "$calls"; TEST_HOP_FAIL=0; TEST_STACK_FAIL=1
    assert_restart_failure snell 'Snell 已重启'
    grep -q '^stack 443 53000$' "$calls"
    : > "$calls"; TEST_STACK_FAIL=0; TEST_FAMILY_FAIL=1
    assert_restart_failure vless 'VLESS 已重启'
    grep -q '^family$' "$calls"
    [ ! -e "$repair" ]
}

test_checksum_strict_mode_rejects_missing_digest() {
    local f="$TEST_ROOT/no-digest"
    printf data > "$f"
    PD_STRICT_CHECKSUM=1
    if verify_release_checksum "$f" demo >/dev/null 2>&1; then return 1; fi
}

test_archive_traversal_is_rejected() {
    printf '%s\n' binary nested/file | archive_paths_are_safe
    if printf '%s\n' '../escape' | archive_paths_are_safe >/dev/null 2>&1; then return 1; fi
}

test_custom_update_requires_sha256() {
    local f="$TEST_ROOT/update-script" called="$TEST_ROOT/curl-called"
    SCRIPT_URL=https://mirror.example.com/install.sh
    DEFAULT_SCRIPT_URL=https://official.example.com/install.sh
    unset PD_SCRIPT_SHA256
    curl_https() { : > "$called"; }
    if fetch_self_update "$f" >/dev/null 2>&1; then return 1; fi
    [ ! -e "$called" ]
}

setup_manager_update() {
    BASE_DIR="$TEST_ROOT/manager-$1"
    INSTALLED_BIN="$TEST_ROOT/bin/pd-$1"
    STATE_FILE="$BASE_DIR/state"
    TMPDIR="$TEST_ROOT/manager-tmp-$1"
    manager_mock_file="$TEST_ROOT/manager-remote-$1"
    mkdir -p "$TMPDIR"
    SCRIPT_URL="$DEFAULT_SCRIPT_URL"
    unset PD_STRICT_CHECKSUM PD_SCRIPT_SHA256 PD_EXPECTED_MANAGER_VERSION
    curl_https() { cp "$manager_mock_file" "${!#}"; }
    systemctl() { : > "$BASE_DIR/service-called"; return 1; }
    record_update() { printf '%s\n' "$*" >> "$BASE_DIR/history"; }
    manager_mock_version() {
        sed "s/^VERSION=.*/VERSION=\"$1\"/" "$ROOT/install.sh" > "$manager_mock_file"
    }
}

test_manager_check_is_read_only() {
    setup_manager_update check
    manager_mock_version 4.10.1
    [ "$(manager_latest_version)" = 4.10.1 ]
    [ ! -e "$BASE_DIR" ] && [ ! -L "$INSTALLED_BIN" ] || return 1
    PD_SCRIPT_SHA256=$(printf '%064d' 0)
    if manager_latest_version >/dev/null 2>&1; then return 1; fi
    [ -z "$(find "$TMPDIR" -mindepth 1 -print -quit)" ]
}

test_manager_update_rejects_invalid_files() {
    setup_manager_update invalid
    mkdir -p "$BASE_DIR"
    manager_mock_version 4.2.1
    cp "$manager_mock_file" "$BASE_DIR/install.sh"
    local scenario
    for scenario in empty missing malformed duplicate foreign truncated syntax downgrade changed; do
        case "$scenario" in
            empty) : > "$manager_mock_file" ;;
            missing) sed '/^VERSION=/d' "$ROOT/install.sh" > "$manager_mock_file" ;;
            malformed) manager_mock_version 4.3..9 ;;
            duplicate) manager_mock_version 4.2.9; echo 'VERSION="4.2.9"' >> "$manager_mock_file" ;;
            foreign) printf '%s\n' '#!/bin/bash' 'VERSION="4.2.9"' 'exit 0' > "$manager_mock_file" ;;
            truncated) sed '/^menu_main$/d' "$ROOT/install.sh" > "$manager_mock_file" ;;
            syntax) manager_mock_version 4.2.9; echo 'if' >> "$manager_mock_file" ;;
            downgrade) manager_mock_version 4.1.9 ;;
            changed) manager_mock_version 4.2.9; PD_EXPECTED_MANAGER_VERSION=4.2.8 ;;
        esac
        if PD_UPDATE=1 self_install >/dev/null 2>&1; then return 1; fi
        [ "$(script_file_version "$BASE_DIR/install.sh")" = 4.2.1 ] || return 1
    done
    [ ! -L "$INSTALLED_BIN" ] && [ ! -e "$BASE_DIR/history" ] && [ ! -e "$BASE_DIR/service-called" ]
}

test_manager_update_rechecks_installed_version() {
    setup_manager_update success
    mkdir -p "$BASE_DIR"
    manager_mock_version 4.2.1
    cp "$manager_mock_file" "$BASE_DIR/install.sh"
    manager_mock_version 4.10.1
    PD_EXPECTED_MANAGER_VERSION=4.10.1 PD_UPDATE=1 self_install >/dev/null
    [ "$(readlink "$INSTALLED_BIN")" = "$BASE_DIR/install.sh" ]
    [ -x "$INSTALLED_BIN" ]
    cmp "$BASE_DIR/install.sh" "$manager_mock_file"
    echo '# keep installed file' >> "$BASE_DIR/install.sh"
    PD_UPDATE=1 self_install >/dev/null
    manager_mock_version 4.9.9
    if PD_UPDATE=1 self_install >/dev/null 2>&1; then return 1; fi
    grep -q '^# keep installed file$' "$BASE_DIR/install.sh"
    [ "$(cat "$BASE_DIR/history")" = 'manager 4.2.1 4.10.1' ]
    [ ! -e "$BASE_DIR/service-called" ]
}

test_sensitive_units_are_mode_600_and_sandboxed() {
    local unit
    SYSTEMD_DIR="$TEST_ROOT/secret-systemd"
    mkdir -p "$SYSTEMD_DIR"
    PD_LISTEN_HOST=0.0.0.0
    write_shadowtls_unit 443 53000 example.com:443 fixture --v3 /opt/shadowtls/shadow-tls
    unit="$SYSTEMD_DIR/shadowtls-snell.service"
    [ "$(stat -f%Lp "$unit" 2>/dev/null || stat -c%a "$unit")" = 600 ]
    grep -q '^DynamicUser=yes$' "$unit"
    grep -q '^ProtectSystem=strict$' "$unit"
    grep -q '^AmbientCapabilities=CAP_NET_BIND_SERVICE$' "$unit"
    write_systemd xray /opt/xray/xray 'run -c /opt/xray/config.json'
    grep -q '^RestrictAddressFamilies=AF_INET AF_INET6$' "$SYSTEMD_DIR/xray.service"
}

test_entry_umask_is_private() {
    [ "$(umask)" = 0077 ] || [ "$(umask)" = 077 ]
}

test_doctor_json_is_read_only() {
    local output rc marker="$TEST_ROOT/doctor-write"
    state_set() { : > "$marker"; return 1; }
    state_installed() { return 1; }
    pkey() { echo "$1"; }; psvc() { echo "$1"; }; pdir() { echo "$TEST_ROOT/$1"; }; pbin() { echo "$TEST_ROOT/$1/bin"; }
    get_ip() { IP=203.0.113.1; IP6=""; PUBLIC_HOST=""; }
    set +e
    output=$(doctor_run 1)
    rc=$?
    set -e
    [ -n "$output" ]
    grep -q '^{' <<< "$output"
    grep -q '"checks"' <<< "$output"
    if grep -qi bbr <<< "$output"; then return 1; fi
    [ ! -e "$marker" ]
    [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]
}

test_unknown_cli_parameter_framework() {
    local output rc
    set +e
    output=$(PD_TEST_MODE=0 "$TEST_SCRIPT" --future-reserved-flag 2>&1)
    rc=$?
    set -e
    [ "$rc" -eq 2 ]
    grep -q '未知参数: --future-reserved-flag' <<< "$output"
}

test_snell_latest_asset_parsing_prefers_rc() {
    local version order
    BASE_DIR="$TEST_ROOT/snell-version"
    ARCH=amd64
    unset PD_SNELL_VERSION PD_STRICT_LATEST
    snell_manual_html() {
        printf '%s\n' \
            '### v6.0.0 Beta' \
            'https://dl.nssurge.com/snell/snell-server-v6.0.0b4-linux-amd64.zip' \
            'https://dl.nssurge.com/snell/snell-server-v6.0.0rc-linux-amd64.zip'
    }
    version=$(snell_get_version 6)
    [ "$version" = v6.0.0rc ]
    order=$(printf 'v6.0.0b4\nv6.0.0rc\nv6.0.0rc2\nv6.0.0\n' | snell_version_sort)
    [ "$(printf '%s\n' "$order" | sed -n '1p')" = v6.0.0 ]
    [ "$(printf '%s\n' "$order" | sed -n '2p')" = v6.0.0rc2 ]
    [ "$(printf '%s\n' "$order" | sed -n '3p')" = v6.0.0rc ]
    [ "$(printf '%s\n' "$order" | sed -n '4p')" = v6.0.0b4 ]
    [ "$(snell_probe_candidates 6 | sed -n '1p')" = v6.0.0rc ]
}

test_hy2_surge_port_hopping_uses_official_parameter() {
    systemctl() { [ "${1:-}" = is-active ]; }
    service_port_family_listening() { [ "$(state_get ignored "listen_$4")" = 1 ]; }
    local output
    IP=203.0.113.10; IP6=""; PUBLIC_HOST=""
    state_get() {
        case "$2" in
            port) echo 443 ;;
            listen_ipv4) echo 1 ;;
            listen_ipv6) echo 0 ;;
            hop) echo 4 ;;
            *) echo "" ;;
        esac
    }
    output_header() { :; }; output_footer() { :; }; gen_qr() { printf 'QR: %s\n' "$1"; }
    output=$(hy2_output 20000 secret)
    grep -Fq 'Proxy = hysteria2, 203.0.113.10, 20000, password=secret, sni=www.bing.com, skip-cert-verify=true, port-hopping=20000-20003' <<< "$output"
    ! grep -Fq 'ports=' <<< "$output"
    grep -Fq 'QR: hysteria2://secret@203.0.113.10:20000-20003?sni=www.bing.com&insecure=1#PD-HY2' <<< "$output"
}

test_hy2_config_export_uses_official_port_hopping() {
    systemctl() { [ "${1:-}" = is-active ]; }
    service_port_family_listening() { [ "$(state_get ignored "listen_$4")" = 1 ]; }
    local output
    IP=203.0.113.10; IP6=""; PUBLIC_HOST=""
    state_installed() { [ "$1" = hy2 ]; }
    state_get() {
        case "$2" in
            port) echo 20000 ;;
            hop) echo 4 ;;
            listen_ipv4) echo 1 ;;
            listen_ipv6) echo 0 ;;
            *) echo "" ;;
        esac
    }
    yaml_value() { [ "$1" = password ] && echo secret; }
    pkey() { echo "$1"; }
    pdir() { echo "$TEST_ROOT/$1"; }
    output=$(show_config_only hy2)
    grep -Fq 'Proxy = hysteria2, 203.0.113.10, 20000, password=secret, sni=www.bing.com, skip-cert-verify=true, port-hopping=20000-20003' <<< "$output"
    ! grep -Fq 'ports=' <<< "$output"
    grep -Fq '# Shadowrocket: hysteria2://secret@203.0.113.10:20000-20003?sni=www.bing.com&insecure=1#PD-HY2' <<< "$output"
}

# 本地模拟独立地址族的 nft/xtables 与 systemd。生成的启动脚本也在隔离 PATH 中运行。
forward_stack_fixture() {
    export PF_ROOT="$TEST_ROOT/stack-$1"
    BASE_DIR="$PF_ROOT/pd"; SYSTEMD_DIR="$PF_ROOT/units"; STATE_FILE="$BASE_DIR/state"
    mkdir -p "$BASE_DIR" "$SYSTEMD_DIR" "$PF_ROOT/bin"
    printf '%s\n' 'PD-proxy owned resource' > "$BASE_DIR/.pd-proxy-owned"
    forward_sysctl_file() { echo "$PF_ROOT/sysctl.conf"; }
    ss() { if [ -f "$PF_ROOT/listeners" ]; then cat "$PF_ROOT/listeners"; fi; }
    systemctl() {
        echo "$*" >> "$PF_ROOT/actions"
        case "$1" in
            is-active)
                case "$3" in pd-forward-dns.timer) [ -f "$PF_ROOT/timer" ] ;; *) [ -f "$PF_ROOT/up" ] ;; esac ;;
            enable) if [ "$2" = --now ]; then : > "$PF_ROOT/timer"; fi ;;
            disable) if [ "$3" = pd-forward-dns.timer ]; then rm -f "$PF_ROOT/timer"; else rm -f "$PF_ROOT/up"; fi ;;
            reload|start)
                if [ -f "$PF_ROOT/fail-once" ]; then rm "$PF_ROOT/fail-once"; return 1; fi
                if [ -f "$PF_ROOT/fail" ]; then return 1; fi
                bash "$BASE_DIR/forward/apply.sh" apply || return 1
                : > "$PF_ROOT/up" ;;
            daemon-reload) ;;
            *) return 1 ;;
        esac
    }
    cat > "$PF_ROOT/bin/nft" <<'MOCK'
#!/usr/bin/env bash
set -eu
case "$*" in
    'list tables')
        for family in ip ip6; do
            if [ -s "$PF_ROOT/$family.table" ]; then echo "table $family pd_port_forward"; fi
        done ;;
    '-a list table '*|'list table '*)
        if [ "$1" = -a ]; then shift; fi
        [ -s "$PF_ROOT/$3.table" ] || exit 1
        cat "$PF_ROOT/$3.table" ;;
    '-c -f -') cat >/dev/null; [ ! -e "$PF_ROOT/bad-nft" ] ;;
    '-f -')
        cat > "$PF_ROOT/batch"
        for family in ip ip6; do
            if grep -Fxq "delete table $family pd_port_forward" "$PF_ROOT/batch"; then rm -f "$PF_ROOT/$family.table"; fi
            if grep -Fxq "table $family pd_port_forward {" "$PF_ROOT/batch"; then
                sed -n "/^table $family pd_port_forward {/,/^}/p" "$PF_ROOT/batch" | sed 's/counter accept/counter packets 2 bytes 300 accept/' > "$PF_ROOT/$family.table"
            fi
        done ;;
    *) exit 2 ;;
esac
MOCK
    cat > "$PF_ROOT/bin/xt" <<'MOCK'
#!/usr/bin/env bash
set -eu
case "${0##*/}" in ip6*) out="$PF_ROOT/v6" ;; *) out="$PF_ROOT/v4" ;; esac
case "$1" in
    --noflush)
        cat > "$out.in"
        if [ "${2:-}" = --test ]; then exit 0; fi
        grep -Fxq ':PD_PORT_FORWARD - [0:0]' "$out.in"
        grep -q -e '^-I FORWARD 1 ' "$out.in" || grep -q -e '^-A FORWARD ' "$out"
        {
            echo '-N PD_PORT_FORWARD'
            echo '-A FORWARD -m comment --comment PD-proxy:forward-jump -j PD_PORT_FORWARD'
            grep '^-A PD_PORT_FORWARD ' "$out.in"
        } > "$out" ;;
    -S) if [ -f "$out" ]; then cat "$out"; fi ;;
    -D|-F) [ -f "$out" ] ;;
    -X) rm -f "$out" ;;
    *) exit 2 ;;
esac
MOCK
    local tool
    for tool in iptables ip6tables iptables-restore ip6tables-restore; do ln -s xt "$PF_ROOT/bin/$tool"; done
    cat > "$PF_ROOT/bin/sysctl" <<'MOCK'
#!/usr/bin/env bash
if [ "$1" = -n ]; then
    if [ -e "$PF_ROOT/ra" ] && [ "$2" = net.ipv6.conf.all.forwarding ]; then echo 0; else echo 1; fi
else echo write >> "$PF_ROOT/sysctl-writes"; fi
MOCK
    cat > "$PF_ROOT/bin/ip" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
    '-6 -o addr show scope global') echo 'inet6 2001:db8::1/64' ;;
    '-6 route show default') echo 'default via fe80::1 dev eth0 proto ra' ;;
    *'route get '*) echo "$4 via fixture dev eth0" ;;
    *) exit 1 ;;
esac
MOCK
    chmod +x "$PF_ROOT/bin/"*
    export PATH="$PF_ROOT/bin:$PATH"
    timeout() {
        [ "$2" = getent ] || return 1
        case "$3" in ahostsv4) cat "$PF_ROOT/dns4" ;; ahostsv6) cat "$PF_ROOT/dns6" ;; *) return 1 ;; esac
    }
    echo '198.51.100.9 STREAM' > "$PF_ROOT/dns4"
    echo '2001:db8::9 STREAM' > "$PF_ROOT/dns6"
}

test_forward_stack_lifecycle() {
    forward_stack_fixture mixed
    local dir="$BASE_DIR/forward" line
    forward_change add "" "" sample both 20000-20002 node.example.org 30000-30002 dual >/dev/null
    forward_runtime_status | grep -q 规则已核对
    grep -Fq 'tcp dport 20001 dnat to 198.51.100.9:30001' "$PF_ROOT/ip.table"
    grep -Fq 'udp dport 20002 dnat to [2001:db8::9]:30002' "$PF_ROOT/ip6.table"
    grep -Fq -- '--ctorigdstport 20000:20002' "$PF_ROOT/v6"
    [ "$(forward_traffic)" = 'pf0001 2400' ]
    [ -f "$PF_ROOT/timer" ]
    line=$(forward_rule_line pf0001)
    forward_change toggle pf0001 "$line" >/dev/null
    [ ! -s "$dir/active" ]
    [ ! -e "$PF_ROOT/timer" ]
    [ ! -s "$PF_ROOT/ip6.table" ]
    if forward_change delete pf0001 "$line" >/dev/null 2>&1; then return 1; fi
    forward_change toggle pf0001 "$(forward_rule_line pf0001)" >/dev/null
    forward_change modify pf0001 "$(forward_rule_line pf0001)" demo udp 20000-20002 2001:db8::2 443 6 >/dev/null
    grep -Fq 'udp dport 20000-20002 dnat to [2001:db8::2]:443' "$PF_ROOT/ip6.table"
    [ ! -s "$PF_ROOT/ip.table" ]
    [ ! -e "$PF_ROOT/timer" ]
    forward_change delete pf0001 "$(forward_rule_line pf0001)" >/dev/null
    [ ! -e "$dir" ]
    [ ! -s "$PF_ROOT/ip6.table" ]
    if grep -q restart "$PF_ROOT/actions"; then return 1; fi
}

test_forward_boot_from_cached_addresses() {
    forward_stack_fixture boot
    local dir="$BASE_DIR/forward"
    forward_change add "" "" boot both 24000-24002 node.example.org 443 dual >/dev/null
    grep -Fxq "ExecStart=$dir/apply.sh apply" "$SYSTEMD_DIR/pd-port-forward.service"
    grep -Fxq "ExecReload=$dir/apply.sh apply" "$SYSTEMD_DIR/pd-port-forward.service"
    grep -Fxq "ExecStart=$BASE_DIR/install.sh --forward-refresh" "$SYSTEMD_DIR/pd-forward-dns.service"
    grep -Fxq 'OnUnitActiveSec=5min' "$SYSTEMD_DIR/pd-forward-dns.timer"
    # 模拟开机时网络已有路由、DNS 尚不可用，只允许读取上次已确认的映射。
    bash "$dir/apply.sh" remove
    [ ! -s "$PF_ROOT/ip.table" ] && [ ! -s "$PF_ROOT/ip6.table" ] || return 1
    : > "$PF_ROOT/dns4"; : > "$PF_ROOT/dns6"
    printf '%s\n' '#!/usr/bin/env bash' 'echo lookup > "$PF_ROOT/unexpected-lookup"' 'exit 1' > "$PF_ROOT/bin/getent"
    chmod +x "$PF_ROOT/bin/getent"
    bash "$dir/apply.sh" apply
    [ ! -e "$PF_ROOT/unexpected-lookup" ]
    forward_check_live "$dir"
    grep -Fq '198.51.100.9:443' "$PF_ROOT/ip.table"
    grep -Fq '[2001:db8::9]:443' "$PF_ROOT/ip6.table"
    if forward_change refresh "" >/dev/null 2>&1; then return 1; fi
    forward_check_live "$dir"
}

test_forward_refresh_dns() {
    forward_stack_fixture dns
    local dir="$BASE_DIR/forward"
    forward_change add "" "" domain tcp 443 node.example.org 8443 dual >/dev/null
    cp "$dir/active" "$PF_ROOT/original"
    : > "$PF_ROOT/actions"
    printf '198.51.100.10 STREAM\n198.51.100.9 STREAM\n' > "$PF_ROOT/dns4"
    forward_change refresh ""
    [ ! -s "$PF_ROOT/actions" ]
    echo '198.51.100.10 STREAM' > "$PF_ROOT/dns4"
    : > "$PF_ROOT/dns6"
    if forward_change refresh "" >/dev/null 2>&1; then return 1; fi
    cmp -s "$dir/active" "$PF_ROOT/original"
    [ ! -s "$PF_ROOT/actions" ]
    echo '2001:db8::10 STREAM' > "$PF_ROOT/dns6"
    forward_change refresh ""
    grep -Fq '198.51.100.10:8443' "$PF_ROOT/ip.table"
    grep -Fq '[2001:db8::10]:8443' "$PF_ROOT/ip6.table"
    [ "$(grep -c '^reload ' "$PF_ROOT/actions")" = 1 ]
    echo '127.0.0.1 STREAM' > "$PF_ROOT/dns4"
    if forward_change refresh "" >/dev/null 2>&1; then return 1; fi
    grep -Fq '198.51.100.10:8443' "$PF_ROOT/ip.table"
}

test_forward_recovery() {
    forward_stack_fixture rollback
    local line backup
    forward_change add "" "" demo tcp 443 198.51.100.1 8443 4 >/dev/null
    line=$(forward_rule_line pf0001)
    : > "$PF_ROOT/fail-once"
    if forward_change delete pf0001 incorrect >/dev/null 2>&1; then return 1; fi
    if forward_change modify pf0001 "$line" demo tcp 444 198.51.100.2 8443 4 >/dev/null 2>&1; then return 1; fi
    [ "$(forward_rule_line pf0001)" = "$line" ]
    forward_check_live "$BASE_DIR/forward"
    : > "$PF_ROOT/fail"
    if forward_change toggle pf0001 "$line" > "$PF_ROOT/message" 2>&1; then return 1; fi
    grep -Fq '已保留备份' "$PF_ROOT/message"
    cleanup_tmpfiles_from 0
    backup=$(find "$BASE_DIR" -name '.recovery-*' -type d)
    [ -d "$backup" ]
    [ "$(cat "$backup/rules")" = "$line" ]
    [ -s "$backup/active" ]
}

test_forward_status_drift_and_ra() {
    forward_stack_fixture status
    forward_change add "" "" one tcp 12000 198.51.100.1 443 4 >/dev/null
    : > "$PF_ROOT/ra"
    if forward_change add "" "" two udp 12001 2001:db8::1 443 6 >/dev/null 2>&1; then return 1; fi
    [ ! -e "$PF_ROOT/sysctl-writes" ]
    forward_check_live "$BASE_DIR/forward"
    sed -i.bak '/dnat to/d' "$PF_ROOT/ip.table"
    if forward_runtime_status >/dev/null; then return 1; fi
    forward_change repair "" >/dev/null
    forward_check_live "$BASE_DIR/forward"
    sed -i.bak 's/--dport 443/--dport 8443/' "$PF_ROOT/v4"
    if forward_runtime_status >/dev/null; then return 1; fi
    mv "$PF_ROOT/v4.bak" "$PF_ROOT/v4"
    : > "$PF_ROOT/ip.table"
    if forward_runtime_status >/dev/null; then return 1; fi
}

test_forward_incremental_nft() {
    local base="$TEST_ROOT/delta" batch
    mkdir -p "$base"
    cat > "$base/old" <<'DATA'
pf0001|4|tcp|3000|198.51.100.1|443|198.51.100.1
pf0002|4|udp|4100-4102|198.51.100.2|4200-4202|198.51.100.2
DATA
    forward_render_nft "$base/old" > "$base/old.nft"
    _PF_NFT4=$(awk '/ comment / {sub(/counter accept/,"counter packets 6 bytes 44 accept"); $0=$0 " # handle " ++h} {print}' "$base/old.nft")
    _PF_NFT6=""
    [ -z "$(forward_nft_batch "$base/old.nft")" ]
    sed 's/198.51.100.1|443/198.51.100.1|8443/' "$base/old" > "$base/changed"
    forward_render_nft "$base/changed" > "$base/new.nft"
    batch=$(forward_nft_batch "$base/new.nft")
    [ "$(grep -c '^delete rule ' <<< "$batch")" = 4 ]
    [ "$(grep -c '^add rule ' <<< "$batch")" = 4 ]
    if grep -Eq 'pf0002|delete table|flush' <<< "$batch"; then return 1; fi
    grep -Fq 'dnat to 198.51.100.1:8443' <<< "$batch"
}

test_forward_ranges_and_conflicts() {
    forward_stack_fixture ranges
    local rules="$BASE_DIR/forward/rules" spec
    mkdir -p "$BASE_DIR/forward"
    printf 'pf0001|0|both|12000-12010|198.51.100.2|443|demo|4\n' > "$rules"
    forward_validate_rules_file
    forward_port_range_conflict 11999 12000
    state_port_range_conflict 12005 12005
    if forward_port_range_conflict 12011 12012; then return 1; fi
    get_all_ports | grep -Fx 12008 >/dev/null
    for spec in 0 01 65536 5-4 2-2 1-65536 1-2-3 -5; do
        if forward_ports "$spec" 2>/dev/null; then return 1; fi
    done
    if forward_port_pair 1000-1010 2000-2009 2>/dev/null; then return 1; fi
    printf 'pf0002|1|tcp|12010|198.51.100.1|443|other\n' >> "$rules"
    if forward_validate_rules_file 2>/dev/null; then return 1; fi
    printf 'pf0002|1|tcp|12010-12020|198.51.100.1|443|other|4\n' > "$rules"
    echo 'udp UNCONN 0 0 0.0.0.0:12014 0.0.0.0:*' > "$PF_ROOT/listeners"
    if forward_check_ports "$rules" 2>/dev/null; then return 1; fi
    : > "$PF_ROOT/listeners"
    printf 'hy2 port=12019 hop=4 status=installed\n' > "$STATE_FILE"
    if forward_check_ports "$rules" 2>/dev/null; then return 1; fi
}

test_forward_legacy_conversion() {
    forward_stack_fixture legacy
    forward_prepare_dir
    local rules="$BASE_DIR/forward/rules"
    echo 'pf0001|1|tcp|20001|198.51.100.10|443|legacy' > "$rules"
    cp "$rules" "$PF_ROOT/original"
    forward_change repair "" >/dev/null
    cmp -s "$rules" "$PF_ROOT/original"
    forward_check_live "$BASE_DIR/forward"
    grep -Fq 'dnat to 198.51.100.10:443' "$PF_ROOT/ip.table"
    if grep -Eq '^restart|^stop' "$PF_ROOT/actions"; then return 1; fi
    echo '# changed' >> "$BASE_DIR/forward/rules.nft"
    if bash "$BASE_DIR/forward/apply.sh" apply >/dev/null 2>&1; then return 1; fi
}

test_forward_family_input() {
    local bad
    for bad in 127.0.0.1 01.1.1.1 999.0.0.0 :: ::1 ::ffff:7f00:1 fe80::1 ff02::1 '-bad.example' 'a..example' 'a.example:443' 'host/' 'a.b|evil'; do
        if forward_validate_host "$bad" 2>/dev/null; then return 1; fi
    done
    [ "$(forward_compact6 2001:0DB8:0000:0000:0000:0000:0000:0001)" = 2001:db8::1 ]
    [ "$(forward_compact6 2001:db8::)" = 2001:db8:: ]
    forward_validate_host fd00::1
    if forward_dns_safe 6 fd00::1; then return 1; fi
    if forward_dns_safe 4 169.254.169.254; then return 1; fi
    menu_forward_prompt_fields >/dev/null 2>&1 <<< $'demo\n3\n20000-20002\nnode.example.org\n3\n30000-30001\n30000-30002'
    [ "$PF_FAMILY" = dual ]
    [ "$PF_TARGET_PORT" = 30000-30002 ]
}

test_forward_foreign_v6() {
    forward_stack_fixture foreign
    forward_prepare_dir
    printf '%s\n' '-N PD_PORT_FORWARD' '-A PD_PORT_FORWARD -j DROP' > "$PF_ROOT/v6"
    if forward_change add "" "" test tcp 443 198.51.100.1 433 4 >/dev/null 2>&1; then return 1; fi
    grep -Fxq -- '-A PD_PORT_FORWARD -j DROP' "$PF_ROOT/v6"
    [ ! -e "$PF_ROOT/actions" ]
    [ ! -s "$BASE_DIR/forward/rules" ]
}

test_forward_numeric_menu_and_probe() {
    local BASE_DIR="$TEST_ROOT/panel-forward" trace="$TEST_ROOT/trace-forward" output
    mkdir -p "$BASE_DIR/forward"
    echo 'pf0037|1|both|4001|198.51.100.1|443|demo' > "$BASE_DIR/forward/rules"
    printf 'pf0037|4|tcp|4001|198.51.100.1|443|198.51.100.1\npf0037|4|udp|4001|198.51.100.1|443|198.51.100.1\n' > "$BASE_DIR/forward/active"
    forward_runtime_status() { echo fixture; }
    forward_traffic() { echo 'pf0037 2048'; }
    forward_check_live() { :; }
    menu_pause() { :; }
    timeout() { echo mock >> "$trace"; }
    run_write_locked() { echo "$1 $2 $3" >> "$trace"; }
    output=$(menu_forwarding <<< $'1\n4\n1\n2\nB')
    grep -Fq '2.0 KiB' <<< "$output"
    grep -Fq 'UDP 请使用真实客户端' <<< "$output"
    [ "$(cat "$trace")" = $'mock\nforward_change toggle pf0037' ]
}

test_forward_guard_unknown_files() {
    forward_stack_fixture unknown
    forward_change add "" "" demo tcp 12000 198.51.100.1 443 4 >/dev/null
    printf original > "$BASE_DIR/forward/unrelated"
    : > "$PF_ROOT/actions"
    if forward_change delete pf0001 "$(forward_rule_line pf0001)" >/dev/null 2>&1; then return 1; fi
    [ "$(cat "$BASE_DIR/forward/unrelated")" = original ]
    [ ! -s "$PF_ROOT/actions" ]
    [ -f "$BASE_DIR/forward/.pd-proxy-owned" ]
    forward_check_live "$BASE_DIR/forward"
}

test_forward_local_and_dual_guards() {
    forward_stack_fixture address
    ip() { echo 'local 198.51.100.1 dev lo src 198.51.100.1'; }
    if forward_change add "" "" loop tcp 12000 198.51.100.1 443 4 >/dev/null 2>&1; then return 1; fi
    unset -f ip
    echo 'fd00::1 STREAM' > "$PF_ROOT/dns6"
    if forward_change add "" "" dual both 19000-19002 node.example.org 443 dual >/dev/null 2>&1; then return 1; fi
    [ ! -e "$PF_ROOT/actions" ]
    [ ! -s "$BASE_DIR/forward/rules" ]
    [ ! -e "$PF_ROOT/ip.table" ]
}

test_forward_rules_generate_owned_dnat_and_masquerade() {
    local dir="$TEST_ROOT/forward-core" rules nft
    mkdir -p "$dir"
    forward_dir() { echo "$dir"; }
    forward_rules_file() { echo "$dir/rules"; }
    forward_nft_file() { echo "$dir/rules.nft"; }
    atomic_write_file() {
        local path="$1" mode="$2"
        cat > "$path"
        chmod "$mode" "$path"
    }
    mktemp_pd() {
        local __name="$1" tmp="$dir/check.nft"
        : > "$tmp"
        printf -v "$__name" '%s' "$tmp"
    }
    nft() { [ "${1:-}" = -c ] && [ "${2:-}" = -f ]; }

    rules=$(forward_rules_file)
    printf '%s\n' 'pf0001|1|both|12000|198.51.100.20|443|demo' > "$rules"
    forward_validate_rules_file
    forward_compile "$rules" /dev/null restore > "$dir/active"
    forward_render_nft "$dir/active" > "$dir/rules.nft"
    nft=$(forward_nft_file)
    grep -Fq 'table ip pd_port_forward' "$nft"
    grep -Fq 'tcp dport 12000 dnat to 198.51.100.20:443 comment "PD-proxy:pf0001"' "$nft"
    grep -Fq 'udp dport 12000 dnat to 198.51.100.20:443 comment "PD-proxy:pf0001"' "$nft"
    grep -Fq 'tcp dport 443 ct original proto-dst 12000 masquerade comment "PD-proxy:pf0001"' "$nft"
    grep -Fq 'udp dport 443 ct original proto-dst 12000 masquerade comment "PD-proxy:pf0001"' "$nft"
}


test_unknown_family_rejects_dual_without_state_write() {
    local marker="$TEST_ROOT/unknown-family"
    service_port_family_probe() { [ "$4" != ipv4 ] || return 2; echo 1; }
    state_set() { : > "$marker"; }
    PD_EFFECTIVE_LISTEN_FAMILY=dual
    if verify_and_record_listen_families snell 443 tcp snell >/dev/null 2>&1; then return 1; fi
    [ ! -e "$marker" ]
    PD_EFFECTIVE_LISTEN_FAMILY=ipv6
    if verify_and_record_listen_families snell 443 tcp snell >/dev/null 2>&1; then return 1; fi
    [ ! -e "$marker" ]
}

test_cached_family_flags_do_not_authorize_output() {
    IP=203.0.113.10; IP6=2001:db8::10; PUBLIC_HOST=""
    state_get() { case "$2" in port) echo 443 ;; *) echo 1 ;; esac; }
    systemctl() { return 0; }
    service_port_family_probe() { [ "$4" != ipv4 ] || return 2; echo 1; }
    output_hosts snell
    [ -z "$OUTPUT_HOST4" ]
    [ "$OUTPUT_HOST6" = '[2001:db8::10]' ]
    service_port_family_probe() { return 2; }
    if output_hosts snell >/dev/null 2>&1; then return 1; fi
    [ -z "$OUTPUT_HOST4$OUTPUT_HOST6" ]
}

forward_runtime_fixture() {
    local dir mock
    dir=$(mktemp -d "$TEST_ROOT/runtime-forward-XXXXXX")
    mock=$(mktemp -d "$TEST_ROOT/runtime-bin-XXXXXX")
    export PF_TEST_DIR="$dir"
    printf '%s\n' 'PD-proxy owned resource' > "$dir/.pd-proxy-owned"
    : > "$dir/rules"
    forward_dir() { echo "$PF_TEST_DIR"; }
    : > "$dir/active"
    echo '# PD-proxy owned resource' > "$dir/rules.nft"
    forward_generate_apply_script
    cat > "$dir/table" <<'TABLE'
table ip pd_port_forward {
 chain prerouting {
 type nat hook prerouting priority dstnat; policy accept;
 }
 chain forward {
 type filter hook forward priority -10; policy accept;
 ct state established,related accept comment "PD-proxy:forward-established"
 }
 chain postrouting {
 type nat hook postrouting priority srcnat; policy accept;
 }
}
TABLE
    printf '%s\n' '-N PD_PORT_FORWARD' '-A PD_PORT_FORWARD -m conntrack --ctstate RELATED,ESTABLISHED -m comment --comment PD-proxy:forward-established -j ACCEPT' > "$dir/iptables"
    cat > "$mock/nft" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
 'list tables') [ ! -e "$PF_TEST_DIR/query-fail" ] || exit 1; echo 'table ip pd_port_forward' ;;
 '-a list table ip pd_port_forward') cat "$PF_TEST_DIR/table" ;;
 *) echo nft-mutation >> "$PF_TEST_DIR/mutations"; [ ! -e "$PF_TEST_DIR/delete-fail" ] ;;
esac
MOCK
    cat > "$mock/iptables" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
 -S) cat "$PF_TEST_DIR/iptables" ;;
 -C) exit 1 ;;
 *) echo iptables-mutation >> "$PF_TEST_DIR/mutations" ;;
esac
MOCK
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1" = -S ]' > "$mock/ip6tables"
    chmod +x "$mock/nft" "$mock/iptables" "$mock/ip6tables"
    export PATH="$mock:$PATH"
}

test_forward_runtime_rejects_foreign_nft_rule() {
    forward_runtime_fixture
    printf '%s\n' 'tcp dport 9999 accept' >> "$PF_TEST_DIR/table"
    if bash "$PF_TEST_DIR/apply.sh" remove >/dev/null 2>&1; then return 1; fi
    [ ! -e "$PF_TEST_DIR/mutations" ]
}

test_forward_runtime_rejects_foreign_iptables_rule() {
    forward_runtime_fixture
    printf '%s\n' '-A PD_PORT_FORWARD -p tcp --dport 9999 -j ACCEPT' >> "$PF_TEST_DIR/iptables"
    if bash "$PF_TEST_DIR/apply.sh" remove >/dev/null 2>&1; then return 1; fi
    [ ! -e "$PF_TEST_DIR/mutations" ]
}

test_forward_runtime_rejects_foreign_jump() {
    forward_runtime_fixture
    printf '%s\n' '-A DOCKER-USER -j PD_PORT_FORWARD' >> "$PF_TEST_DIR/iptables"
    if bash "$PF_TEST_DIR/apply.sh" remove >/dev/null 2>&1; then return 1; fi
    [ ! -e "$PF_TEST_DIR/mutations" ]
}

test_forward_runtime_query_and_delete_failures() {
    forward_runtime_fixture
    : > "$PF_TEST_DIR/query-fail"
    if bash "$PF_TEST_DIR/apply.sh" remove >/dev/null 2>&1; then return 1; fi
    [ ! -e "$PF_TEST_DIR/mutations" ]
    rm "$PF_TEST_DIR/query-fail"
    : > "$PF_TEST_DIR/delete-fail"
    if bash "$PF_TEST_DIR/apply.sh" remove >/dev/null 2>&1; then return 1; fi
    ! grep -q iptables "$PF_TEST_DIR/mutations"
}

test_forward_runtime_owned_cleanup_and_marker() {
    forward_runtime_fixture
    bash -n "$PF_TEST_DIR/apply.sh"
    bash "$PF_TEST_DIR/apply.sh" remove || { echo "owned cleanup failed"; return 1; }
    grep -q nft-mutation "$PF_TEST_DIR/mutations" || { echo "missing nft mutation"; return 1; }
    grep -q iptables-mutation "$PF_TEST_DIR/mutations" || { echo "missing iptables mutation"; return 1; }
    rm "$PF_TEST_DIR/mutations" "$PF_TEST_DIR/.pd-proxy-owned"
    if bash "$PF_TEST_DIR/apply.sh" remove >/dev/null 2>&1; then return 1; fi
    [ ! -e "$PF_TEST_DIR/mutations" ]
}

test_acceptance_checks_content_and_all_requests() {
    local mock="$TEST_ROOT/accept-bin" output digest
    mkdir -p "$mock"
    export ACCEPT_CALLS="$TEST_ROOT/accept-calls"
    cat > "$mock/curl" <<'MOCK'
#!/usr/bin/env bash
[ "$1" = -q ] || exit 98
proxy=0; bypass=0; out=''
while [ "$#" -gt 0 ]; do
 case "$1" in
  --proxy) [ "$2" = socks5h://127.0.0.1:1080 ] || exit 97; proxy=1; shift ;;
  --noproxy) [ -z "$2" ] || exit 96; bypass=1; shift ;;
  --output) out="$2"; shift ;;
 esac
 shift
done
[ "$proxy$bypass" = 11 ] || exit 95
echo call >> "$ACCEPT_CALLS"
[ "${ACCEPT_FAIL:-0}" = 0 ] || exit 7
printf accepted > "$out"
printf 200
MOCK
    chmod +x "$mock/curl"
    PATH="$mock:$PATH"; export PATH
    printf accepted > "$TEST_ROOT/expected-body"
    digest=$(sha256_file "$TEST_ROOT/expected-body")
    output=$(bash "$ROOT/tests/accept-proxy.sh" socks5h://127.0.0.1:1080 https://example.invalid/probe "$digest")
    grep -q '3 passed, 0 failed' <<< "$output"
    [ "$(wc -l < "$ACCEPT_CALLS" | tr -d ' ')" = 3 ]
    if output=$(bash "$ROOT/tests/accept-proxy.sh" socks5h://127.0.0.1:1080 https://example.invalid/probe "$(printf '%064d' 0)" 2>/dev/null); then return 1; fi
    grep -q '0 passed, 3 failed' <<< "$output"
    if output=$(ACCEPT_FAIL=1 bash "$ROOT/tests/accept-proxy.sh" socks5h://127.0.0.1:1080 https://example.invalid/probe "$digest" 2>/dev/null); then return 1; fi
    grep -q '0 passed, 3 failed' <<< "$output"
}

test_public_hostname_cannot_bypass_unconfirmed_family() {
    IP=203.0.113.10; IP6=2001:db8::10; PUBLIC_HOST=proxy.example.com
    state_get() { echo 443; }
    systemctl() { return 0; }
    service_port_family_probe() { [ "$4" != ipv4 ] || return 2; echo 1; }
    output_hosts snell
    [ -z "$OUTPUT_HOST4" ]
    [ "$OUTPUT_HOST6" = '[2001:db8::10]' ]
    IP6=""
    fetch_public_ip() { return 1; }
    if output_hosts snell >/dev/null 2>&1; then return 1; fi
    service_port_family_probe() { echo 1; }
    output_hosts snell
    [ "$OUTPUT_HOST4" = proxy.example.com ]
}

test_surge_export_ipv6_format_and_uri_preservation() {
    local dir="$TEST_ROOT/surge-export" output family tls proto TEST_EXPORT_HOP
    mkdir -p "$dir" "$dir/systemd"
    printf fixture > "$dir/.password"
    SYSTEMD_DIR="$dir/systemd"
    pkey() { echo "$1"; }
    pdir() { echo "$dir"; }
    state_installed() { return 0; }
    systemctl() { [ "$1" = is-active ]; }
    service_port_family_listening() { [ "$4" = ipv6 ] || [ "$family" = dual ]; }
    state_get() { case "$2" in port) echo 443 ;; hop) echo "$TEST_EXPORT_HOP" ;; esac; }
    conf_value() { echo fixture; }
    yaml_value() { echo fixture; }
    snell_installed_major() { echo 6; }
    snell_current_mode() { [ "$tls" = 1 ] && echo unsafe-raw || echo default; }
    snell_shadowtls_unit_values() {
        [ "$tls" = 1 ] || return 1
        printf 'fixture\nexample.com:443\n3\n'
    }
    output_header() { :; }; output_footer() { :; }
    PUBLIC_HOST=""; IP6=2001:db8::42
    for family in ipv6 dual; do
        IP=""; [ "$family" != dual ] || IP=203.0.113.10
        for tls in 0 1; do
            for TEST_EXPORT_HOP in 0 3; do
                for proto in snell hy2; do
                    output=$(show_config_only "$proto")
                    ! grep -Eq '^Proxy(-IPv6)? = [^,]+, \[' <<< "$output"
                    grep -Eq '^Proxy(-IPv6)? = [^,]+, 2001:db8::42, 443,' <<< "$output"
                    if [ "$family" = dual ]; then
                        grep -Eq '^Proxy = [^,]+, 203\.0\.113\.10, 443,' <<< "$output"
                    else
                        ! grep -q '^Proxy-IPv6' <<< "$output"
                    fi
                    case "$proto" in
                        snell)
                            grep -Fq 'version=6' <<< "$output"
                            if [ "$tls" = 1 ]; then grep -Fq 'mode=unsafe-raw' <<< "$output"; fi
                            output=$(snell_output 443 fixture)
                            grep -Eq '^Proxy(-IPv6)? = snell, 2001:db8::42, 443,' <<< "$output"
                            ! grep -Eq '^Proxy(-IPv6)? = snell, \[' <<< "$output" ;;
                        hy2)
                            grep -Fq '@[2001:db8::42]:443' <<< "$output"
                            if [ "$TEST_EXPORT_HOP" = 3 ]; then
                                grep -Fq '@[2001:db8::42]:443-445?' <<< "$output"
                            fi ;;
                    esac
                done
            done
        done
    done
}

test_menu_invalid_input_and_cancellation() {
    local choice=unchanged rc=0
    menu_choice choice "1 2 B" 1 >/dev/null <<< $'oops\n2'
    [ "$choice" = 2 ]
    menu_choice choice "1 2 B" 1 >/dev/null <<< ''
    [ "$choice" = 1 ]
    menu_choice choice "1 2 B" 1 >/dev/null <<< B || rc=$?
    [ "$rc" = 2 ]
    rc=0
    menu_choice choice "1 2 B" 1 </dev/null || rc=$?
    [ "$rc" = 2 ]
}

test_menu_field_retries_without_exiting() {
    local selected=old
    menu_field selected '端口' '' validate_port '端口' >/dev/null 2>&1 <<< $'bad\n70000\n12345'
    [ "$selected" = 12345 ]
    local rc=0
    menu_field selected '端口' '' validate_port '端口' >/dev/null <<< B || rc=$?
    [ "$rc" = 2 ]
    [ "$selected" = 12345 ]
}

test_menu_action_reports_failure_without_false_success() {
    local output marker="$TEST_ROOT/menu-false-success"
    menu_failure() { return 23; }
    output=$(menu_action menu_failure 2>&1)
    grep -q '退出码 23' <<< "$output"
    ! grep -q '操作结束\|已取消' <<< "$output"
    [[ $- == *e* ]]
    menu_cancel() { _PD_MENU_CANCELLED=1; return 2; }
    output=$(menu_action menu_cancel)
    grep -q '已取消' <<< "$output"
    ! grep -q '操作未完成' <<< "$output"
    worker_exit_two() { return 2; }
    output=$(menu_action worker_exit_two 2>&1)
    grep -q '操作未完成' <<< "$output"
    ! grep -q '已取消' <<< "$output"
    # Real write worker must still stop after the first failure in UI contexts.
    write_lock_acquire() { _PD_LOCK_DEPTH=1; }
    write_lock_release() { _PD_LOCK_DEPTH=0; }
    ui_worker_failure() { false; : > "$1"; }
    menu_action run_write_locked ui_worker_failure "$marker" >/dev/null 2>&1
    [ ! -e "$marker" ]
}

test_menu_pause_does_not_consume_redirected_input() {
    local remaining
    { menu_pause; IFS= read -r remaining; [ "$remaining" = next ]; } <<< next
}

test_home_displays_independent_service_states() {
    local output
    pkey() { echo "$1"; }; pname() { echo "$1"; }; psvc() { echo "$1"; }
    state_installed() { [ "$1" != vless ]; }
    state_get() { case "$2" in port) echo 443 ;; version) echo v6.0.0 ;; esac; }
    snell_current_mode() { echo unshaped; }
    systemctl() {
        case "$2" in snell) echo active ;; shadowtls-snell) echo failed ;; *) echo inactive ;; esac
    }
    mkdir -p "$SYSTEMD_DIR"
    : > "$SYSTEMD_DIR/shadowtls-snell.service"
    output=$(show_status)
    grep -q 'snell  运行中' <<< "$output"
    grep -Fq '模式 unshaped（加密、无流量整形）' <<< "$output"
    grep -q 'ShadowTLS: 异常' <<< "$output"
    grep -q 'hy2  已停止' <<< "$output"
    grep -q 'vless  未安装' <<< "$output"
    grep -q '管理脚本 v' <<< "$output"
    ! grep -Eq 'ONLINE|OFFLINE|[╔║◆]' <<< "$output"
}

test_panel_layouts() {
    local output COLUMNS=80 ARCH=arm64 OS_PRETTY='Debian GNU/Linux 12 (bookworm)' MEM_AVAIL=1024
    pkey() { echo "$1"; }; psvc() { echo "$1"; }
    pname() { case "$1" in snell) echo Snell ;; hy2) echo Hysteria2 ;; vless) echo VLESS ;; esac; }
    state_installed() { [ "$1" != vless ]; }
    state_get() { case "$2" in port) echo 443 ;; version) echo v6.0.0 ;; esac; }
    snell_current_mode() { echo unsafe-raw; }
    systemctl() {
        case "$2" in snell) echo active ;; shadowtls-snell) echo failed ;; *) echo inactive ;; esac
    }
    SYSTEMD_DIR="$TEST_ROOT/panel"
    mkdir -p "$SYSTEMD_DIR"
    : > "$SYSTEMD_DIR/shadowtls-snell.service"
    output=$(menu_main <<< Q)
    grep -Eq 'Snell v6 +运行中 +443 +v6.0.0' <<< "$output"
    grep -Eq 'unsafe-raw 未加密 +/ +ShadowTLS 异常' <<< "$output"
    grep -Eq '\[1\] 安装协议 +\[2\] 管理协议' <<< "$output"
    grep -Fq '[4] 故障诊断' <<< "$output"
    grep -Fq '[6] 卸载管理' <<< "$output"
    if grep -Eq '端口转发  0 条规则|VLESS +未安装' <<< "$output"; then return 1; fi
    grep -Fq '可用内存 1024 MB' <<< "$output"
    grep -Fq '真实客户端验证' <<< "$output"
    if [[ "$output" = *$'\033'* ]]; then return 1; fi
    COLUMNS=40
    output=$(menu_main <<< Q)
    grep -Fxq '  [1] 安装协议' <<< "$output"
    grep -Fxq '  [2] 管理协议' <<< "$output"
    grep -Fq '端口 443  /  v6.0.0' <<< "$output"
    grep -Fxq '    unsafe-raw 未加密' <<< "$output"
    grep -Fxq '    ShadowTLS 异常' <<< "$output"
    grep -Eq 'Hysteria2 +已停止' <<< "$output"
    if grep -Eq 'VLESS +未安装' <<< "$output"; then return 1; fi
    state_installed() { return 1; }
    output=$(menu_main <<< Q)
    grep -Fq '暂无服务' <<< "$output"
    forward_rule_count() { echo 2; }
    output=$(menu_main <<< Q)
    grep -Fq '端口转发  2 条规则' <<< "$output"
    if grep -q '暂无服务' <<< "$output"; then return 1; fi
}

test_panel_width_and_alignment() {
    local COLUMNS width output
    for width in '' unset 0 39 40 63 080 '80+1' 999999999; do
        COLUMNS=$width
        ui_measure </dev/null
        [ "$UI_WIDE" = 0 ]
    done
    COLUMNS=64
    ui_measure </dev/null
    [ "$UI_WIDE" = 1 ]
    [ "$(ui_cells 'Snell v6 管理')" = 13 ]
    output=$(ui_pair 3 '启用 ShadowTLS' 4 '修改 ShadowTLS')
    [ "$(ui_cells "${output%%\[4\]*}")" = 32 ]
    COLUMNS=40
    ui_measure </dev/null
    [ "$UI_WIDE" = 0 ]
}

test_panel_update_layout() {
    local UPDATE_NAME=Hysteria2 UPDATE_STATUS=newer UPDATE_CURRENT=v2.14.1 UPDATE_TARGET=v2.15.0
    local UPDATE_CHANNEL=正式版 UPDATE_HINT='' output COLUMNS=64
    ui_measure </dev/null
    output=$(ui_update_row 5)
    grep -Eq '\[5\] Hysteria2 +可更新 +v2.14.1 → v2.15.0' <<< "$output"
    [ "$(ui_cells "$output")" -le 64 ]
    COLUMNS=40
    ui_measure </dev/null
    output=$(ui_update_row 5)
    grep -Fxq '      v2.14.1 → v2.15.0  正式版' <<< "$output"
    UPDATE_STATUS=error; UPDATE_CHANNEL=''; UPDATE_TARGET=''
    UPDATE_HINT='版本查询失败，无法读取 GitHub API，请检查网络或请求限额'
    output=$(ui_update_row 5)
    grep -Fq '查询失败' <<< "$output"
    grep -Fxq '      无法读取 GitHub API' <<< "$output"
    if grep -Fq '[5]' <<< "$output"; then return 1; fi
}

test_forward_display_separates_enabled_and_runtime() {
    local UI_RULE_PATH="$TEST_ROOT/ui-forward-rules" output
    printf 'pf0001|1|tcp|12000|198.51.100.20|443|demo\n' > "$UI_RULE_PATH"
    forward_rules_file() { echo "$UI_RULE_PATH"; }
    forward_runtime_status() { echo '需修复'; return 1; }
    forward_traffic() { :; }
    output=$(forward_show_rules)
    grep -q '需修复' <<< "$output"
    grep -q '已启用' <<< "$output"
    ! grep -q '运行中' <<< "$output"
}

test_install_wizard_cancel_never_starts_write() {
    local marker="$TEST_ROOT/cancel-install-write" rc=0
    run_write_locked() { : > "$marker"; }
    menu_install >/dev/null 2>&1 < <(printf '1\nB\n') || rc=$?
    [ "$rc" = 2 ]
    [ ! -e "$marker" ]
    rc=0
    # EOF at the hidden ShadowTLS password prompt must cancel, not install.
    menu_install >/dev/null 2>&1 < <(printf '1\n3\n2\n1\n3\n') || rc=$?
    [ "$rc" = 2 ]
    [ ! -e "$marker" ]
}

test_forward_wizard_preserves_prior_fields() {
    menu_forward_prompt_fields >/dev/null 2>&1 < <(printf 'demo\ninvalid\n3\nbad\n12000\ninvalid\n198.51.100.20\n70000\n443\n')
    [ "$PF_NAME" = demo ]
    [ "$PF_PROTO" = both ]
    [ "$PF_LISTEN" = 12000 ]
    [ "$PF_TARGET" = 198.51.100.20 ]
    [ "$PF_TARGET_PORT" = 443 ]
}

test_shadowtls_custom_sni_and_preserved_defaults() {
    PD_OPT_SNELL_TLS_SNI=www.microsoft.com
    menu_prompt_shadowtls_options 0 >/dev/null 2>&1 < <(printf '4\nnode.example.com\n2\n\n')
    [ "$PD_OPT_SNELL_TLS_SNI" = node.example.com ]
    [ "$PD_OPT_SNELL_TLS_VERSION" = v2 ]
    snell_shadowtls_unit_values() { printf 'fixture\nkept.example.com:443\n2\n'; }
    menu_prompt_shadowtls_options 1 >/dev/null < <(printf '\n\n\n')
    [ "$PD_OPT_SNELL_TLS_SNI" = kept.example.com ]
    [ "$PD_OPT_SNELL_TLS_VERSION" = v2 ]
    [ "$PD_OPT_SNELL_TLS_PASS" = fixture ]
}

test_forward_return_keeps_main_menu_alive() {
    local marker="$TEST_ROOT/main-menu-update"
    show_status() { :; }
    forward_show_rules() { :; }
    menu_update_center() { echo center >> "$marker"; }
    run_write_locked() { printf '%s\n' "$1" >> "$marker"; }
    # Return from forwarding, then select update; EOF/Q must not affect services.
    ( menu_main ) >/dev/null < <(printf '3\nB\n5\nQ\n')
    [ "$(cat "$marker")" = center ]
}

test_protocol_menu_scope() {
    local output
    [ "$ALL_PROTOS" = "snell hy2 vless" ]
    [ "${UPDATE_COMPONENTS[*]}" = "manager snell shadowtls hy2 vless" ]
    if resolve_proto anytls >/dev/null; then return 1; fi
    if declare -F anytls_get_version >/dev/null; then return 1; fi
    pkey() { echo "$1"; }; pname() { echo "$1"; }
    state_installed() { [ "$1" = snell ]; }
    snell_installed_major() { echo 6; }
    menu_vless_config() { echo chosen-vless; }
    output=$(menu_install <<< $'4\n3')
    [[ "$output" == *无效选择* && "$output" == *chosen-vless* ]]
    if grep -Eiq 'anytls|sing-box' <<< "$output"; then return 1; fi
    state_installed() { [ "$1" = vless ]; }
    menu_protocol_manage_generic() { echo "manage-$1"; }
    output=$(menu_manage <<< $'4\n3')
    [[ "$output" == *无效选择* && "$output" == *manage-vless* ]]
    if grep -Eiq 'anytls|sing-box' <<< "$output"; then return 1; fi
}

test_previous_install_preserved_on_update() {
    setup_manager_update previous-install
    mkdir -p "$BASE_DIR"
    manager_mock_version 4.2.8
    cp "$manager_mock_file" "$BASE_DIR/install.sh"
    manager_mock_version "$VERSION"
    local legacy='anytls status=installed port=10443 fw_backend=ufw fw_owned=ufw fw_spec=10443 fw_proto=tcp'
    echo "$legacy" > "$STATE_FILE"
    PD_UPDATE=1 self_install >/dev/null
    [ "$(script_file_version "$INSTALLED_BIN")" = "$VERSION" ]
    [ "$(cat "$STATE_FILE")" = "$legacy" ]
    [ ! -e "$BASE_DIR/service-called" ]
    state_set vless port 11443
    grep -Fxq "$legacy" "$STATE_FILE"
    state_port_range_conflict 10440 10445 vless
    [ "$(get_all_ports)" = 10443 ]
    pkey() { echo "$1"; }; pname() { echo "$1"; }
    detect_os() { :; }; detect_arch() { :; }; get_ip() { :; }
    show_config_only() { echo "$1" > "$BASE_DIR/unexpected"; return 1; }
    run_export >/dev/null
    [ ! -e "$BASE_DIR/unexpected" ]
    if grep -qi anytls "$BASE_DIR/export.conf"; then return 1; fi
}

test_remove_all_respects_retired_resources() {
    local BASE_DIR="$TEST_ROOT/remove-legacy" trace="$TEST_ROOT/remove-trace"
    local STATE_FILE="$BASE_DIR/state" original
    mkdir -p "$BASE_DIR"
    original=$'forward status=installed\nanytls port=10443 status=installed\nsnell status=installed'
    echo "$original" > "$STATE_FILE"
    local INSTALLED_BIN="$TEST_ROOT/remove-legacy-bin" SYSTEMD_DIR="$TEST_ROOT/remove-legacy-units"
    pkey() { echo "$1"; }; pname() { echo "$1"; }; psvc() { echo "$1"; }
    pdir() { echo "$TEST_ROOT/remove-legacy-dir/$1"; }
    forward_assert_owned() { :; }
    forward_remove_all() { echo reached >> "$trace"; return 1; }
    if remove_all --yes >/dev/null 2>&1; then return 1; fi
    [ ! -e "$trace" ]
    [ "$(cat "$STATE_FILE")" = "$original" ]
    echo $'forward status=installed\nvless status=installed\nanytls status=uninstalled' > "$STATE_FILE"
    if remove_all --yes >/dev/null 2>&1; then return 1; fi
    [ "$(cat "$trace")" = reached ]
}

test_retired_domain_does_not_affect_other_nodes() {
    unset PD_PUBLIC_HOST
    PD_PUBLIC_IPV4=192.0.2.42 PD_PUBLIC_IPV6=2001:db8::42
    PD_ANYTLS_DOMAIN=old.example PD_ANYTLS_BACKEND=sing-box get_ip
    [ -z "$PUBLIC_HOST" ] && [ "$IP" = 192.0.2.42 ] && [ "$IP6" = 2001:db8::42 ]
}

test_parallel_updates_retry_failures() {
    setup_upgrade_fixture retry
    local output
    manager_latest_version() {
        local attempt
        echo manager >> "$UPGRADE_LOG"
        for ((attempt=0;attempt<100;attempt++)); do
            if [ -f "$UPGRADE_ROOT/ready" ]; then echo "$VERSION"; return 0; fi
            sleep 0.02
        done
        return 1
    }
    hy2_get_version() {
        echo hy2 >> "$UPGRADE_LOG"
        if [ ! -f "$UPGRADE_ROOT/ready" ]; then : > "$UPGRADE_ROOT/ready"; return 1; fi
        echo v2.10.0
    }
    snell_manual_html() { echo snell >> "$UPGRADE_LOG"; echo '### v6.0.0b1'; }
    state_del vless
    rm "$SYSTEMD_DIR/shadowtls-snell.service"
    menu_pause() { :; }
    run_write_locked() { echo "$1 $2" >> "$UPGRADE_LOG"; }
    output=$(menu_update_center <<< $'1\nF\n1\ny\nQ')
    grep -Fq '[F] 重试失败项目' <<< "$output"
    grep -Fq '[1] hy2' <<< "$output"
    grep -Fq '当前 v1.9.0 → 目标 v2.10.0' <<< "$output"
    if grep -Eq '未安装|VLESS|shadowtls' <<< "$output"; then return 1; fi
    # 确认更新后会重新查询全部组件，首次 F 只重查失败的 HY2。
    [ "$(grep -c '^manager$' "$UPGRADE_LOG")" = 2 ]
    [ "$(grep -c '^snell$' "$UPGRADE_LOG")" = 2 ]
    [ "$(grep -c '^hy2$' "$UPGRADE_LOG")" = 3 ]
    [ "$(grep -c '^upgrade_protocol hy2$' "$UPGRADE_LOG")" = 1 ]
}

test_update_refresh_discards_old_offer() {
    setup_upgrade_fixture refresh
    manager_latest_version() {
        if [ -f "$UPGRADE_ROOT/queried" ]; then return 1; fi
        : > "$UPGRADE_ROOT/queried"; echo 4.10.0
    }
    run_write_locked() { echo "$1" >> "$UPGRADE_LOG"; }
    menu_pause() { :; }
    local output
    output=$(menu_update_center <<< $'R\n1\nn\nQ')
    grep -Fq '查询失败' <<< "$output"
    grep -Fq '当前 v6.0.0b1 → 目标 v6.0.0rc2' <<< "$output"
    [ ! -s "$UPGRADE_LOG" ]
}

test_retired_tuning_update() {
    setup_manager_update tuning
    mkdir -p "$BASE_DIR"
    manager_mock_version 4.2.9
    cp "$manager_mock_file" "$BASE_DIR/install.sh"
    manager_mock_version "$VERSION"
    local legacy='system bbr_sysctl_owned=1 bbr_persist_owned=1 tc_fq_applied=1 mss_owned=1 swap_owned=1 xanmod_repo_owned=1 speedtest_owned=1'
    printf '%s\n' "$legacy" > "$STATE_FILE"
    PD_UPDATE=1 self_install >/dev/null
    [ "$(script_file_version "$INSTALLED_BIN")" = "$VERSION" ]
    [ "$(cat "$STATE_FILE")" = "$legacy" ]
    [ ! -e "$BASE_DIR/service-called" ]
    if grep -Eiq 'bbr|xanmod|speedtest|swapoff|tcp_congestion_control|apply_mss_clamp' "$ROOT/install.sh"; then return 1; fi
}

setup_removal_fixture() {
    BASE_DIR="$TEST_ROOT/remove-$1"
    STATE_FILE="$BASE_DIR/state"
    SYSTEMD_DIR="$TEST_ROOT/units-$1"
    INSTALLED_BIN="$TEST_ROOT/remove-bin-$1"
    trace="$TEST_ROOT/remove-log-$1"
    mkdir -p "$BASE_DIR" "$SYSTEMD_DIR"
    printf 'system swap_owned=1 bbr_persist_owned=1\n' > "$STATE_FILE"
    printf 'VERSION="4.3.0"\n' > "$BASE_DIR/install.sh"
    ln -s "$BASE_DIR/install.sh" "$INSTALLED_BIN"
    pkey() { echo "$1"; }; pname() { echo "$1"; }; psvc() { echo "$1"; }
    pdir() { echo "$SYSTEMD_DIR/$1"; }
    pbin() { echo "$SYSTEMD_DIR/$1/server"; }
    forward_assert_owned() { :; }
    forward_rule_count() { echo 3; }
    forward_remove_all() { echo forward >> "$trace"; }
    uninstall_protocol() { echo "$1" >> "$trace"; }
    systemctl() { echo unexpected >> "$trace"; return 1; }
}

test_remove_preview_read_only() {
    setup_removal_fixture preview
    mkdir "$(pdir vless)"
    : > "$(pbin vless)"; chmod +x "$(pbin vless)"
    echo 'Description=PD-proxy: fixture' > "$SYSTEMD_DIR/vless.service"
    echo 'vless status=installed' >> "$STATE_FILE"
    local output rc=0
    PD_YES=1 remove_all --menu > "$TEST_ROOT/preview" <<< n || rc=$?
    [ "$rc" = 3 ]
    output=$(cat "$TEST_ROOT/preview")
    grep -Fq '端口转发规则 3 条' <<< "$output"
    grep -Fq 'vless 服务' <<< "$output"
    grep -Fq '旧版系统调优记录' <<< "$output"
    grep -Fq 'pd 入口' <<< "$output"
    [ ! -e "$(pdir vless)/.pd-proxy-owned" ]
    [ ! -e "$trace" ] && [ -f "$STATE_FILE" ] && [ -L "$INSTALLED_BIN" ]
}

test_remove_preflight_conflicts() {
    setup_removal_fixture conflict
    : > "$BASE_DIR/unknown"
    if remove_all --yes >/dev/null 2>&1; then return 1; fi
    [ ! -e "$trace" ]
    rm "$BASE_DIR/unknown"
    echo 'vless status=installed' >> "$STATE_FILE"
    echo 'Description=foreign' > "$SYSTEMD_DIR/vless.service"
    if remove_all --yes >/dev/null 2>&1; then return 1; fi
    [ ! -e "$trace" ]
    echo 'Description=PD-proxy: fixture' > "$SYSTEMD_DIR/vless.service"
    mkdir "$(pdir vless)"
    echo 'foreign' > "$(pdir vless)/.pd-proxy-owned"
    if remove_all --yes >/dev/null 2>&1; then return 1; fi
    [ ! -e "$trace" ]
    echo 'PD-proxy owned resource' > "$(pdir vless)/.pd-proxy-owned"
    forward_assert_owned() { return 1; }
    if remove_all --yes >/dev/null 2>&1; then return 1; fi
    [ ! -e "$trace" ] && [ -f "$STATE_FILE" ] && [ -L "$INSTALLED_BIN" ]
}

test_orphan_shadowtls_blocks_removal() {
    setup_removal_fixture orphan
    local shadow_dir
    shadow_dir=$(pdir shadowtls)
    mkdir "$shadow_dir"
    if remove_all --yes > "$TEST_ROOT/orphan-preview" 2>&1; then return 1; fi
    grep -Fq '状态外的 ShadowTLS' "$TEST_ROOT/orphan-preview"
    [ -d "$shadow_dir" ] && [ ! -e "$trace" ] && [ -f "$STATE_FILE" ]
    echo 'snell status=installed' >> "$STATE_FILE"
    echo 'Description=PD-proxy: fixture' > "$SYSTEMD_DIR/shadowtls-snell.service"
    echo foreign > "$shadow_dir/.pd-proxy-owned"
    if remove_all --yes > "$TEST_ROOT/orphan-preview" 2>&1; then return 1; fi
    grep -Fq 'ShadowTLS 所有权标记不匹配' "$TEST_ROOT/orphan-preview"
    [ ! -e "$trace" ] && [ -f "$STATE_FILE" ]
}

test_removal_scopes() {
    setup_removal_fixture scope
    run_write_locked() { [ "$1" = uninstall_protocol ] || return 1; "$@"; }
    echo 'vless status=installed' >> "$STATE_FILE"
    remove_selected forward </dev/null >/dev/null
    remove_selected vless <<< n >/dev/null
    [ ! -e "$trace" ]
    remove_selected vless <<< yes >/dev/null
    [ "$(cat "$trace")" = vless ]
    remove_selected forward <<< yes >/dev/null
    [ "$(cat "$trace")" = $'vless\nforward' ]
    [ -L "$INSTALLED_BIN" ] && [ -e "$STATE_FILE" ]
    remove_all --yes >/dev/null
    [ "$(cat "$trace")" = $'vless\nforward\nforward\nvless' ]
    [ ! -L "$INSTALLED_BIN" ] && [ ! -e "$BASE_DIR" ]
}

test_remove_all_stops_on_worker_failure() {
    setup_removal_fixture worker
    local _PD_IN_WRITE_WORKER=1
    printf 'hy2 status=installed hop=0\nvless status=installed\n' >> "$STATE_FILE"
    uninstall_protocol() {
        echo "$1" >> "$SYSTEMD_DIR/attempts"
        false
        : > "$SYSTEMD_DIR/skipped-error"
    }
    if remove_all --yes >/dev/null 2>&1; then return 1; fi
    [ "$(cat "$SYSTEMD_DIR/attempts")" = hy2 ]
    [ ! -e "$SYSTEMD_DIR/skipped-error" ]
    [ -f "$STATE_FILE" ] && [ -L "$INSTALLED_BIN" ]
}

test_simplified_menu_routes() {
    setup_upgrade_fixture routes
    menu_pause() { :; }
    show_status() { ui_measure; }
    doctor_run() { echo doctor >> "$UPGRADE_LOG"; }
    run_write_locked() { echo "$1 $2" >> "$UPGRADE_LOG"; }
    systemctl() { echo active; }
    ( menu_main ) <<< $'4\n6\n1\n2\n2\nB\nQ' >/dev/null
    [ "$(cat "$UPGRADE_LOG")" = $'doctor\nremove_selected hy2\nremove_selected forward' ]
    local output
    output=$(menu_protocol_manage_generic hy2 <<< $'2\n4\n1\nQ')
    if grep -Fq '修改目标' <<< "$output"; then return 1; fi
    grep -Fq '无效选择' <<< "$output"
    grep -Fxq 'restart_service hy2' "$UPGRADE_LOG"
    menu_vless_edit() { echo edit >> "$UPGRADE_LOG"; }
    ( menu_protocol_manage_generic vless ) <<< $'2\nQ' >/dev/null
    grep -Fxq edit "$UPGRADE_LOG"
}

test_config_partial_failure() {
    local output rc style
    pkey() { echo "$1"; }; pname() { echo "$1"; }
    state_installed() { return 0; }
    show_config_only() { [ "$1" != snell ] || return 1; echo "$2-$1"; }
    for style in plain full; do
        rc=0
        output=$(show_config "$style" 2>&1) || rc=$?
        [ "$rc" = 1 ]
        grep -Fq "$style-hy2" <<< "$output"
        grep -Fq "$style-vless" <<< "$output"
        grep -Fq '未能输出配置： snell' <<< "$output"
    done
}

test_parallel_public_ip() {
    local calls="$TEST_ROOT/parallel-ips" n
    unset PD_PUBLIC_HOST PD_PUBLIC_IPV4 PD_PUBLIC_IPV6
    curl_https() {
        echo probe >> "$calls"
        for ((n=0; n<60; n++)); do
            if [ "$(wc -l < "$calls")" -eq 6 ]; then
                case "$*" in *-4*) echo 203.0.113.12 ;; *) echo 2001:db8::12 ;; esac
                return 0
            fi
            sleep .02
        done
        return 1
    }
    get_ip
    [ "$IP" = 203.0.113.12 ] && [ "$IP6" = 2001:db8::12 ]
}

test_config_ip_scope() {
    local calls="$TEST_ROOT/selected-ip" family=ipv4
    unset PD_PUBLIC_HOST PD_PUBLIC_IPV4 PD_PUBLIC_IPV6
    state_get() { echo 443; }; systemctl() { return 0; }
    service_port_family_listening() { [ "$4" = "$family" ]; }
    fetch_public_ip() { echo "$1" >> "$calls"; if [ "$1" = 4 ]; then echo 203.0.113.5; else return 1; fi; }
    get_ip config
    [ ! -e "$calls" ]
    output_hosts snell
    output_hosts hy2
    [ "$(cat "$calls")" = 4 ]
    family=ipv6
    if output_hosts vless 2>/dev/null; then return 1; fi
    if output_hosts snell 2>/dev/null; then return 1; fi
    [ "$(cat "$calls")" = $'4\n6' ]
    [ -z "$OUTPUT_HOST4$OUTPUT_HOST6" ]
    PD_PUBLIC_IPV6=2001:db8::5 get_ip config
    output_hosts snell
    [ "$OUTPUT_HOST6" = '[2001:db8::5]' ] && [ "$(cat "$calls")" = $'4\n6' ]
}

test_manager_entry_fast_path() {
    local BASE_DIR="$TEST_ROOT/fast-entry" INSTALLED_BIN="$TEST_ROOT/fast-pd" _PD_SCRIPT_SOURCE trace="$TEST_ROOT/entry-log"
    mkdir "$BASE_DIR"
    : > "$BASE_DIR/install.sh"; chmod 755 "$BASE_DIR/install.sh"
    ln -s "$BASE_DIR/install.sh" "$INSTALLED_BIN"
    _PD_SCRIPT_SOURCE="$INSTALLED_BIN"
    run_write_locked() { echo "$1" >> "$trace"; }
    ensure_manager_entry
    [ ! -e "$trace" ]
    PD_UPDATE=1 ensure_manager_entry
    _PD_SCRIPT_SOURCE="$TEST_SCRIPT" ensure_manager_entry
    rm "$INSTALLED_BIN"
    ensure_manager_entry
    [ "$(grep -c '^self_install$' "$trace")" = 3 ]
}

test_diagnostic_summary() {
    local output rc=0 ALL_PROTOS=snell
    get_ip() { IP=203.0.113.1; IP6=""; PUBLIC_HOST=""; }
    doctor_protocol() { doctor_add sample fail 'fixture'; doctor_add other warn 'review'; }
    output=$(doctor_run 0) || rc=$?
    [ "$rc" = 1 ]
    grep -Eq '正常 [0-9]+ 项 +警告 [1-9][0-9]* 项 +异常 [1-9][0-9]* 项' <<< "$output"
    show_status() { ui_measure; }
    output=$(menu_main <<< $'4\nQ' 2>&1)
    grep -Fq '诊断未修改系统' <<< "$output"
    if grep -Eq '回滚|下一步可运行' <<< "$output"; then return 1; fi
}

test_cli_config_modes() {
    local script="$TEST_ROOT/config-cli.sh" output rc action
    awk '
        /^# 注册协议表/ {
            print "check_root() { :; }; detect_os() { :; }; detect_arch() { :; }; get_mem() { :; }"
            print "show_status() { echo overview; }"
            print "pname() { echo \"$1\"; }; pkey() { echo \"$1\"; }; state_installed() { return 0; }"
            print "show_config_only() { [ \"$1\" != snell ] || return 1; echo \"$2-$1\"; }"
        }
        { print }
    ' "$TEST_SCRIPT" > "$script"
    for action in --config-all --show; do
        rc=0
        output=$(PD_TEST_MODE=0 bash "$script" "$action" 2>&1) || rc=$?
        [ "$rc" = 1 ]
        if [ "$action" = --show ]; then
            [[ "$output" = overview* ]]
            grep -q 'full-vless' <<< "$output"
        else
            if grep -q overview <<< "$output"; then return 1; fi
            grep -q 'plain-vless' <<< "$output"
        fi
        grep -Fq '未能输出配置： snell' <<< "$output"
    done
}

test_ip_shared_budget() {
    local calls="$TEST_ROOT/ip-budget"
    unset PD_PUBLIC_HOST PD_PUBLIC_IPV4 PD_PUBLIC_IPV6
    fetch_public_ip() { echo "$1 $3" >> "$calls"; return 1; }
    get_ip config
    resolve_public_ips 1 0
    _PD_IP_DEADLINE=$SECONDS
    resolve_public_ips 0 1 2>/dev/null
    [ "$(cat "$calls")" = '4 5' ]
    [ -z "$IP$IP6" ]
}

run_test "real CLI config modes preserve later results and show status only on --show" test_cli_config_modes
run_test "separate protocol address probes share one time budget" test_ip_shared_budget
run_test "configuration display continues after errors and reports partial failures" test_config_partial_failure
run_test "public address probes run concurrently for both families and all sources" test_parallel_public_ip
run_test "config queries only confirmed families once per operation" test_config_ip_scope
run_test "valid installed manager bypasses write lock but updates and repairs do not" test_manager_entry_fast_path
run_test "diagnostic totals preserve failure and avoid rollback advice" test_diagnostic_summary
run_test "parallel checks retry failed components and offer only available upgrades" test_parallel_updates_retry_failures
run_test "refresh discards a previously available update after a failed query" test_update_refresh_discards_old_offer
run_test "manager upgrade preserves retired system tuning and drops tuning commands" test_retired_tuning_update
run_test "removal preview is read-only even when legacy ownership could be migrated" test_remove_preview_read_only
run_test "removal preflight rejects conflicts before clearing forwarding" test_remove_preflight_conflicts
run_test "unregistered or foreign ShadowTLS directories block removal before forwarding" test_orphan_shadowtls_blocks_removal
run_test "protocol, forwarding and complete removal obey their own scopes" test_removal_scopes
run_test "complete uninstall stops after an intermediate worker error and retains management" test_remove_all_stops_on_worker_failure
run_test "simplified menus isolate diagnosis, service management and uninstall actions" test_simplified_menu_routes

run_test "only supported protocols are offered by the menus and update center" test_protocol_menu_scope
run_test "manager update preserves retired service state and port ownership" test_previous_install_preserved_on_update
run_test "remove-all checks retired services before changing managed resources" test_remove_all_respects_retired_resources
run_test "legacy domain settings cannot replace another protocol's public host" test_retired_domain_does_not_affect_other_nodes
run_test "rollback respects a previously stopped ShadowTLS frontend" test_rollback_respects_stopped_frontend
run_test "address detection failures are not reported as missing credentials" test_config_address_failure_message
run_test "failed recovery retains private backups after worker cleanup" test_failed_rollback_preserves_backup
run_test "successful recovery cleans snapshots and respects stopped services" test_recovery_cleanup_and_stopped_service
run_test "GitHub release checks reject interrupted, malformed and ambiguous tags" test_github_release_queries
run_test "release errors have actionable hints" test_release_query_hints
run_test "single-stack hostnames probe only the confirmed family and preserve dual-stack output" test_hostname_single_stack_detection
run_test "IPv6 boundary colons and interrupted IP lookups are rejected" test_invalid_ipv6_edges
run_test "failed configuration output preserves the previous export" test_export_preserves_previous_on_failure
run_test "returning from forwarding keeps the main menu available" test_forward_return_keeps_main_menu_alive
run_test "ShadowTLS custom SNI input and retained v2 defaults work" test_shadowtls_custom_sni_and_preserved_defaults
run_test "Snell installs encrypted v6 modes and leaves v4/v5 unchanged" test_snell_new_install_modes
run_test "ShadowTLS enable saves the direct mode" test_snell_enable_preserves_mode
run_test "disabling ShadowTLS after migration restores the original encrypted direct mode" test_snell_restore_direct_mode
run_test "legacy migration preserves Snell settings and updates both Surge addresses" test_snell_legacy_migration
run_test "legacy migration rolls back when IPv6 verification fails" test_snell_migration_rollback
run_test "migration refuses other majors, mismatched backends and ambiguous configs" test_snell_migration_guards
run_test "legacy mode warns in doctor and the migration menu requires explicit confirmation" test_snell_migration_menu
run_test "Snell v6 direct switching preserves the configuration, state and both client addresses" test_snell_direct_round_trip
run_test "Snell direct switching refuses stale, unsafe, ambiguous and ShadowTLS configurations" test_snell_direct_guards
run_test "Snell direct switching rolls back restart, IPv6 and state failures in isolation" test_snell_direct_rollback
run_test "Snell direct switching leaves stopped nodes alone and reports unsuccessful recovery" test_snell_direct_stopped_and_failed_restore
run_test "Snell direct menu respects return, EOF, unchanged mode and explicit confirmation" test_snell_direct_menu
run_test "installation wizard cancellation/EOF never starts a write" test_install_wizard_cancel_never_starts_write
run_test "forward wizard retries only invalid fields and retains earlier input" test_forward_wizard_preserves_prior_fields
run_test "menu rejects invalid choices and handles defaults, cancellation and EOF" test_menu_invalid_input_and_cancellation
run_test "field errors reprompt without losing prior values or exiting" test_menu_field_retries_without_exiting
run_test "UI results distinguish failure/cancel and preserve write-worker errexit" test_menu_action_reports_failure_without_false_success
run_test "noninteractive UI pause preserves input" test_menu_pause_does_not_consume_redirected_input
run_test "home reports Snell and ShadowTLS states independently" test_home_displays_independent_service_states
run_test "panel keeps status, warnings and navigation readable on wide and narrow screens" test_panel_layouts
run_test "panel detects width safely and aligns mixed Chinese and ASCII labels" test_panel_width_and_alignment
run_test "panel shows update keys only for available upgrades and wraps version details" test_panel_update_layout
run_test "forward enabled flag does not claim runtime success" test_forward_display_separates_enabled_and_runtime

run_test "Surge install/export IPv6 syntax preserves URI brackets and Snell v6 modes" test_surge_export_ipv6_format_and_uri_preservation
run_test "public hostname cannot bypass an unconfirmed address family" test_public_hostname_cannot_bypass_unconfirmed_family
run_test "unknown families reject explicit dual/IPv6 before recording state" test_unknown_family_rejects_dual_without_state_write
run_test "cached family flags cannot authorize unconfirmed output" test_cached_family_flags_do_not_authorize_output
run_test "systemd helper preserves unmarked nft rules" test_forward_runtime_rejects_foreign_nft_rule
run_test "systemd helper preserves foreign iptables rules before nft deletion" test_forward_runtime_rejects_foreign_iptables_rule
run_test "systemd helper preserves foreign references to its chain" test_forward_runtime_rejects_foreign_jump
run_test "systemd helper stops on query or deletion failure" test_forward_runtime_query_and_delete_failures
run_test "systemd helper cleans owned resources and rejects missing markers" test_forward_runtime_owned_cleanup_and_marker
run_test "client acceptance requires repeated requests and matching content" test_acceptance_checks_content_and_all_requests

run_test "test runner preserves errexit after an earlier failed assertion" test_framework_errexit_self_check
run_test "explicit transaction rollback survives die/exit" test_transaction_control_flow
run_test "no ERR rollback trap is installed" test_no_err_rollback_trap
run_test "mktemp tracking remains in the caller shell" test_mktemp_tracking
run_test "transaction subshell tempfiles are scoped and cleaned" test_transaction_tmpfiles_are_scoped_and_cleaned
run_test "zip extraction cleans temp directories on every path" test_extract_zip_binary_cleans_all_paths
run_test "all upgrade candidates are staged separately using the correct assets" test_stage_protocol_binaries
run_test "failed staging cleans partial files and preserves existing binaries" test_stage_protocol_failure_isolated
run_test "Hysteria2 update center follows redirects on the official release API" test_hy2_update_source
run_test "Hysteria2 rejects invalid app tags and failed transfers with partial data" test_hy2_bad_release_responses
run_test "Hysteria2 downloads and checksum lookups use the same repository for both architectures" test_hy2_release_assets
run_test "ShadowTLS versions are read from the existing binary and release tag" test_shadowtls_version_detection
run_test "systemd dollar credentials round-trip literally" test_systemd_dollar_credentials_round_trip
run_test "multiline installed ports are matched exactly and rechecked" test_multiline_port_matching_and_recheck
run_test "verify_port enforces the requested transport" test_transport_specific_verification
run_test "ShadowTLS layers and HY2 hop are strictly verified" test_layered_transport_verification
run_test "HY2 guarded systemd helper rejects foreign nft rules and query failures" test_hy2_hop_runtime_guard
run_test "HY2 legacy units are checked before direct and implicit stops" test_hy2_hop_legacy_guard
run_test "unowned firewall rules are never deleted" test_unowned_firewall_rule_is_untouched
run_test "stale upgrade backups are rejected before service stop" test_upgrade_rejects_stale_backup_before_stop
run_test "backup creation failure stops upgrade before service stop" test_upgrade_stops_when_backup_creation_fails
run_test "update center reads all versions and isolates unavailable sources" test_update_checks_read_only_and_partial_failure
run_test "menu requires confirmation and forwards only the selected offer" test_update_menu_confirmation
run_test "real update CLI and fresh write worker dispatch only the selected component" test_update_cli_entry_points
run_test "unchanged, older, failed and stale offers never stop services" test_upgrade_unchanged_or_changed_offer
run_test "HY2 and Xray upgrades never touch Snell or ShadowTLS" test_upgrade_protocol_isolation
run_test "verification failure restores each component without unrelated restarts" test_upgrade_rollback_isolated
run_test "Snell and ShadowTLS upgrade their binaries independently" test_shadowtls_upgrades_independently
run_test "ShadowTLS refuses mismatched units and stopped Snell, and reuses installed binary" test_shadowtls_preflight_and_reconfigure
run_test "repeat install preserves versions and requires explicit mode changes" test_repeat_install_preserves_mode
run_test "history is bounded and preserves unowned files" test_update_history_bounds_and_ownership
run_test "foreign same-name resources are preserved" test_unknown_resource_protection
run_test "atomic state writer rejects symlinks" test_state_symlink_rejected
run_test "write lock rejects symlink paths" test_lock_symlink_rejected
run_test "write lock isolates errexit and preserves caller state" test_run_write_locked_isolates_errexit_and_releases
run_test "write lock captures scoped temp cleanup before EXIT" test_run_write_locked_captures_tmp_cleanup_start
run_test "write lock reports release failure after a successful operation" test_run_write_locked_reports_release_failure
run_test "HY2 Surge port hopping uses the official parameter" test_hy2_surge_port_hopping_uses_official_parameter
run_test "HY2 config/export uses the official port hopping parameter" test_hy2_config_export_uses_official_port_hopping
run_test "port forwarding stack lifecycle" test_forward_stack_lifecycle
run_test "port forwarding starts from cached dual-stack targets without DNS" test_forward_boot_from_cached_addresses
run_test "port forwarding refresh dns" test_forward_refresh_dns
run_test "port forwarding recovery" test_forward_recovery
run_test "port forwarding status drift and ra" test_forward_status_drift_and_ra
run_test "port forwarding incremental nft" test_forward_incremental_nft
run_test "port forwarding ranges and conflicts" test_forward_ranges_and_conflicts
run_test "port forwarding legacy conversion" test_forward_legacy_conversion
run_test "port forwarding family input" test_forward_family_input
run_test "port forwarding foreign v6" test_forward_foreign_v6
run_test "port forwarding numeric menu and probe" test_forward_numeric_menu_and_probe
run_test "port forwarding guard unknown files" test_forward_guard_unknown_files
run_test "port forwarding local and dual guards" test_forward_local_and_dual_guards
run_test "port forwarding generates owned DNAT and masquerade rules" test_forward_rules_generate_owned_dnat_and_masquerade
run_test "IPv6-only outputs use bare Surge hosts and bracketed URI hosts" test_ipv6_only_protocol_outputs
run_test "dual-stack output keeps one primary and one IPv6 addition" test_dual_stack_output_is_not_duplicated
run_test "uninstall CLI preserves a failing operation exit code" test_uninstall_failure_exit_is_preserved
run_test "unknown CLI parameters have a reserved rejection test" test_unknown_cli_parameter_framework
run_test "Snell latest asset parsing prefers RC over beta headings" test_snell_latest_asset_parsing_prefers_rc
run_test "public IP discovery is HTTPS-consistent and supports overrides" test_ip_https_consensus_and_overrides
run_test "unknown public endpoints never generate configuration" test_no_unknown_endpoint_output
run_test "extra CLI arguments exit 2 before privileged work" test_cli_arity_is_exit_2
run_test "listen-family auto handles bindv6only" test_listen_family_respects_bindv6only
run_test "service listeners use ss address-family filters" test_service_listener_uses_ss_family_filters
run_test "verified address families are persisted" test_verified_families_are_recorded_and_enforced
run_test "doctor checks every owned iptables family" test_doctor_checks_each_owned_iptables_family
run_test "doctor JSON fails on confirmed listen-family drift" test_doctor_confirmed_family_drift_fails_json
run_test "doctor treats IPv6 wildcard IPv4 reachability as unknown" test_doctor_ipv6_wildcard_ipv4_is_unknown
run_test "doctor warns when listen families cannot be confirmed" test_doctor_unconfirmed_family_probe_warns
run_test "Snell logs include both ShadowTLS layers" test_shadowtls_log_reads_both_units
run_test "stop failures never report a stopped service" test_stop_service_failure_paths
run_test "start verification failures never report a started service" test_start_service_failure_paths
run_test "restart verification failures never report a restarted service" test_restart_service_failure_paths
run_test "strict checksum mode rejects unavailable digests" test_checksum_strict_mode_rejects_missing_digest
run_test "archive traversal paths are rejected" test_archive_traversal_is_rejected
run_test "custom update URLs require a pinned SHA-256" test_custom_update_requires_sha256
run_test "manager checks verify content and leave no persistent files" test_manager_check_is_read_only
run_test "manager rejects incomplete, invalid, downgraded and changed downloads" test_manager_update_rejects_invalid_files
run_test "manager updates only to a newer version and never touches services" test_manager_update_rechecks_installed_version
run_test "argv credential units are private and sandboxed" test_sensitive_units_are_mode_600_and_sandboxed
run_test "script entry applies umask 077" test_entry_umask_is_private
run_test "doctor JSON remains read-only" test_doctor_json_is_read_only
run_test "Xray, Snell and HY2 require matching dual-stack socket evidence" test_dual_socket_evidence
run_test "HY2 listen addresses for all families with and without hopping" test_hy2_listen_config
run_test "VLESS uses chosen SNI consistently in QR, URI and dual-stack exports" test_vless_sni_outputs
run_test "VLESS legacy settings preserve the previous client name" test_vless_legacy_default
run_test "VLESS validates targets, SNI lists and fingerprints before probing" test_vless_input_rules
run_test "VLESS preflight requires verified TLS 1.3 and h2 and redacts diagnostics" test_vless_target_probe
run_test "Xray checks current configuration with the candidate before stopping" test_vless_preflight_before_stop
run_test "VLESS edits preserve credentials, port and other protocols and reject stale choices" test_vless_change
run_test "VLESS target or native test failure leaves all files and services untouched" test_vless_change_rejected
run_test "VLESS restart and listener failures restore all settings" test_vless_change_rollback
run_test "VLESS fingerprint-only and inactive edits never start a service" test_vless_change_inactive_and_fp
run_test "VLESS menus support custom settings and require confirmation for changes" test_vless_menu
run_test "VLESS doctor reports drift and target checks without exposing credentials" test_vless_doctor

echo "$passes passed, $failures failed"
[ "$failures" -eq 0 ]
