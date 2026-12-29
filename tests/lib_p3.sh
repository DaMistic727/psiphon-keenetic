#!/bin/sh
# Phase 3 test helpers: isolated release fixtures, PATH mocks, installed-layout
# assertions, service helpers. Sourced after tests/lib.sh (which supplies the
# assertion framework, TEST_BASE, TEST_SHELL_BIN, ALL_ROOTS and cleanup trap).
# shellcheck disable=SC2034  # globals are consumed by Phase 3 test files
# shellcheck disable=SC2154  # variables provided by tests/lib.sh
# shellcheck disable=SC2012  # ls -A gives a portable directory listing for assertions

P3_REAL_DATE=$(PATH="$BASE_PATH" command -v date 2>/dev/null || printf '/bin/date')
P3_REAL_PS=$(PATH="$BASE_PATH" command -v ps 2>/dev/null || printf '/bin/ps')
P3_REAL_OD=$(PATH="$BASE_PATH" command -v od 2>/dev/null || printf '/usr/bin/od')
P3_SETSID=$(PATH="$BASE_PATH" command -v setsid 2>/dev/null || true)
P3_PERL=$(PATH="$BASE_PATH" command -v perl 2>/dev/null || true)

p3_set_paths() {
    P3_PREFIX="$ROOT/opt"
    P3_LIB_DIR="$P3_PREFIX/lib/psiphon"
    P3_CURRENT_FILE="$P3_LIB_DIR/current"
    P3_SETTINGS="$P3_PREFIX/etc/psiphon/settings.conf"
    P3_TEMPLATE="$P3_PREFIX/etc/psiphon/psiphon.config.in"
    P3_CONFIG="$P3_PREFIX/etc/psiphon/psiphon.config"
    P3_DATA_DIR="$P3_PREFIX/var/lib/psiphon/data"
    P3_RUN_DIR="$ROOT/tmp/psiphon/run"
    P3_STATE_DIR="$ROOT/tmp/psiphon/state"
    P3_LOG_DIR="$ROOT/tmp/psiphon/log"
    P3_INIT="$P3_PREFIX/etc/init.d/S99psiphon"
    P3_CLI="$P3_PREFIX/bin/psiphon"
    P3_CLI_PATH="$P3_CLI"
    P3_MOCKBIN="$ROOT/mockbin"
    P3_MOCKCURLBIN="$ROOT/mockcurlbin"
    P3_MOCKCONF="$ROOT/mockconf"
    P3_RELEASE_DIR="$ROOT/release"
    P3_SYSTEM_ALLOWED="$ROOT/sysbin"
    P3_CA_FILE="$P3_PREFIX/etc/ssl/certs/ca-certificates.crt"
    P3_RELEASE_BASE="https://mirror.test/psiphon/releases"
}

p3_build_sysbin() {
    mkdir -p "$P3_SYSTEM_ALLOWED"
    for _p3t in \
        awk basename busybox cat chmod cmp cp cut date dd df diff dirname du \
        env expr false find grep gzip gunzip head hostname id install ln ls \
        mkdir mktemp mv od openssl ps pwd readlink rm rmdir sed sh sha256sum \
        shasum sleep sort stat sync tail tar tee touch tr true uname uniq wc \
        xargs yes zcat python3
    do
        _p3p=$(PATH="$BASE_PATH" command -v "$_p3t" 2>/dev/null || true)
        case "$_p3p" in
            /*)
                if [ ! -e "$P3_SYSTEM_ALLOWED/$_p3t" ] && [ ! -L "$P3_SYSTEM_ALLOWED/$_p3t" ]; then
                    ln -s "$_p3p" "$P3_SYSTEM_ALLOWED/$_p3t" 2>/dev/null || true
                fi
                ;;
        esac
    done
}

p3_install_mocks() {
    for _p3m in opkg uname od df id ps date; do
        install_script "$TESTS_DIR/mock-p3-tool.sh" "$P3_MOCKBIN/$_p3m"
    done
    install_script "$TESTS_DIR/mock-p3-tool.sh" "$P3_MOCKCURLBIN/curl"
}

p3_reset_mock_conf() {
    rm -rf "$P3_MOCKCONF"
    mkdir -p "$P3_MOCKCONF"
    printf '1000\n' > "$P3_MOCKCONF/id_u"
    printf '1048576\n' > "$P3_MOCKCONF/df_avail"
    printf 'aarch64\n' > "$P3_MOCKCONF/uname_m"
    printf '%s\n' "$P3_RELEASE_BASE" > "$P3_MOCKCONF/release_base"
    {
        printf 'PID USER TIME COMMAND\n'
        printf '1 root 0:00 init\n'
    } > "$P3_MOCKCONF/ps.default"
    printf '%s\n' "$P3_MOCKCONF/ps.default" > "$P3_MOCKCONF/ps_output_file"
}

p3_conf_set() {
    mkdir -p "$P3_MOCKCONF"
    printf '%s\n' "$2" > "$P3_MOCKCONF/$1"
}

p3_conf_unset() {
    rm -f "$P3_MOCKCONF/$1"
}

p3_clear_mock_logs() {
    rm -f "$P3_MOCKCONF"/*.log
}

p3_export_env() {
    export PSIPHON_ROOT="$ROOT"
    export PSIPHON_REPO="test-owner/psiphon-keenetic"
    export PSIPHON_RELEASE_BASE_URL="$P3_RELEASE_BASE"
    export PSIPHON_NET_TCP_FILE="$ROOT/net_tcp"
    export PSIPHON_NET_TCP6_FILE="$ROOT/net_tcp6"
    export PSIPHON_NONINTERACTIVE=1
    export P3_MOCK_CONF="$P3_MOCKCONF"
    export P3_REAL_DATE
    export P3_REAL_PS
    export P3_REAL_OD
    export MOCK_RELEASE_DIR="$P3_RELEASE_DIR"
    export PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH"
    unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
}

p3_net_files_init() {
    {
        printf '%s\n' '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
    } > "$ROOT/net_tcp"
    {
        printf '%s\n' '  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
    } > "$ROOT/net_tcp6"
}

p3_stop_old_root_services() {
    _p3s_old=${1:-}
    [ -n "$_p3s_old" ] && [ -d "$_p3s_old" ] || return 0
    # Stop default service and any remaining named-instance processes so a new
    # isolated test root can bind the default port(s) on Linux without EADDRINUSE.
    if [ -f "$_p3s_old/tmp/psiphon/run/supervisor.pid" ] || \
       [ -f "$_p3s_old/tmp/psiphon/run/client.pid" ] || \
       [ -f "$_p3s_old/tmp/psiphon/run/watchdogd.pid" ] || \
       [ -d "$_p3s_old/tmp/psiphon/instances" ]; then
        stop_root_processes "$_p3s_old" 2>/dev/null || true
        for _p3s_idir in "$_p3s_old"/tmp/psiphon/instances/*; do
            [ -d "$_p3s_idir" ] || continue
            for _p3s_pf in "$_p3s_idir/run/supervisor.pid" \
                           "$_p3s_idir/run/client.pid" \
                           "$_p3s_idir/run/watchdogd.pid"; do
                [ -r "$_p3s_pf" ] || continue
                IFS= read -r _p3s_pid < "$_p3s_pf" || _p3s_pid=""
                case "$_p3s_pid" in
                    ''|*[!0-9]*) continue ;;
                esac
                kill -TERM "$_p3s_pid" 2>/dev/null || true
            done
        done
        sleep 0.3
    fi
    return 0
}

p3_root_new() {
    if [ -n "${ROOT:-}" ]; then
        p3_stop_old_root_services "$ROOT"
    fi
    ROOT=$(mktemp -d "$TEST_BASE/p3t.XXXXXX") || {
        echo "cannot create temp root under $TEST_BASE" >&2
        exit 1
    }
    ALL_ROOTS="$ALL_ROOTS $ROOT"
    p3_set_paths
    mkdir -p "$P3_PREFIX" "$P3_MOCKBIN" "$P3_MOCKCURLBIN" "$P3_MOCKCONF" \
        "$P3_RELEASE_DIR" "$P3_SYSTEM_ALLOWED"
    p3_install_mocks
    p3_build_sysbin
    p3_reset_mock_conf
    p3_net_files_init
    p3_fixture_ca_enable
    p3_export_env
}

p3_fixture_ca_enable() {
    mkdir -p "${P3_CA_FILE%/*}"
    printf '%s\n' 'TEST-ONLY CA BUNDLE' > "$P3_CA_FILE"
}

p3_fixture_ca_disable() {
    rm -f "$P3_CA_FILE"
}

p3_system_ca_exists() {
    [ -r "/etc/ssl/certs/ca-certificates.crt" ]
}

p3_seed_tcp4() {
    _p3s4_addr=$1
    _p3s4_port=$2
    _p3s4_hex=$(printf '%04X' "$_p3s4_port")
    {
        printf '%s\n' '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
        printf '   0: %s:%s 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 100 0 0 10 0\n' \
            "$_p3s4_addr" "$_p3s4_hex"
    } > "$ROOT/net_tcp"
}

p3_seed_tcp6() {
    _p3s6_addr=$1
    _p3s6_port=$2
    _p3s6_hex=$(printf '%04X' "$_p3s6_port")
    {
        printf '%s\n' '  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
        printf '   0: %s:%s 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 100 0 0 10 0\n' \
            "$_p3s6_addr" "$_p3s6_hex"
    } > "$ROOT/net_tcp6"
}

p3_sha256_file() {
    _p3sha_file=$1
    if PATH="$BASE_PATH" command -v sha256sum >/dev/null 2>&1; then
        PATH="$BASE_PATH" sha256sum "$_p3sha_file" | awk '{print $1}'
    elif PATH="$BASE_PATH" command -v shasum >/dev/null 2>&1; then
        PATH="$BASE_PATH" shasum -a 256 "$_p3sha_file" | awk '{print $1}'
    elif PATH="$BASE_PATH" command -v openssl >/dev/null 2>&1; then
        PATH="$BASE_PATH" openssl dgst -sha256 "$_p3sha_file" | awk '{print $NF}'
    else
        echo "no sha256 tool found" >&2
        return 1
    fi
}

p3_build_archive() {
    _pba_ver=$1
    _pba_arch=$2
    _pba_client=$3
    _pba_out=$4
    _pba_name="psiphon-keenetic-${_pba_ver}-${_pba_arch}"
    _pba_build="$ROOT/p3build.$$"
    _pba_root="$_pba_build/$_pba_name"

    if [ ! -f "$REPO_DIR/install.sh" ]; then
        echo "p3_build_archive: $REPO_DIR/install.sh is missing" >&2
        return 1
    fi
    rm -rf "$_pba_build"
    mkdir -p "$_pba_root/bin" "$_pba_root/sbin" "$_pba_root/etc/init.d" \
        "$_pba_root/etc/psiphon"

    cp "$REPO_DIR/bin/psiphon" "$_pba_root/bin/psiphon" || return 1
    mkdir -p "$_pba_root/lib" || return 1
    cp "$REPO_DIR"/lib/*.sh "$_pba_root/lib/" || return 1
    for _pba_s in psiphon-run psiphon-supervisor psiphon-watchdog psiphon-watchdogd psiphon-check-youtube psiphon-check-gemini psiphon-check-custom psiphon-ndm; do
        cp "$REPO_DIR/sbin/$_pba_s" "$_pba_root/sbin/$_pba_s" || return 1
    done
    case "$_pba_client" in
        working)
            cp "$TESTS_DIR/fake-client-p3.sh" "$_pba_root/sbin/psiphon-tunnel-core" || return 1
            ;;
        broken)
            {
                printf '#!/bin/sh\n'
                printf 'exit 1\n'
            } > "$_pba_root/sbin/psiphon-tunnel-core"
            ;;
        slow_broken)
            {
                printf '#!/bin/sh\n'
                printf 'sleep 1.5\n'
                printf 'exit 1\n'
            } > "$_pba_root/sbin/psiphon-tunnel-core"
            ;;
        slow_start)
            cp "$TESTS_DIR/fake-client-p3.sh" "$_pba_root/sbin/psiphon-tunnel-core" || return 1
            printf '5\n' > "$_pba_root/sbin/.start-delay"
            ;;
        socks_hang|socks_http|socks_short|socks_eof|socks_badversion|socks_unsupported)
            cp "$TESTS_DIR/fake-client-p3.sh" "$_pba_root/sbin/psiphon-tunnel-core" || return 1
            printf '%s\n' "${_pba_client#socks_}" > "$_pba_root/sbin/.socks5-mode"
            ;;
        *)
            echo "p3_build_archive: unknown client mode $_pba_client" >&2
            return 1
            ;;
    esac
    if [ -n "${PSIPHON_TEST_PROBE_BIN:-}" ] && [ -x "$PSIPHON_TEST_PROBE_BIN" ]; then
        cp "$PSIPHON_TEST_PROBE_BIN" "$_pba_root/sbin/psiphon-probe" || return 1
    else
        cp "$TESTS_DIR/mock-psiphon-probe.sh" "$_pba_root/sbin/psiphon-probe" || return 1
    fi
    cp "$REPO_DIR/etc/init.d/S99psiphon" "$_pba_root/etc/init.d/S99psiphon" || return 1
    cp "$REPO_DIR/etc/psiphon/settings.conf" "$_pba_root/etc/psiphon/settings.conf" || return 1
    cp "$REPO_DIR/etc/psiphon/psiphon.config.in" "$_pba_root/etc/psiphon/psiphon.config.in" || return 1
    cp "$REPO_DIR/LICENSE" "$_pba_root/LICENSE" || return 1
    printf '%s\n' "$_pba_ver" > "$_pba_root/VERSION"
    _pba_probe_sha=$(p3_sha256_file "$_pba_root/sbin/psiphon-probe") || return 1
    {
        printf 'FORMAT_VERSION=1\n'
        printf 'PACKAGE_VERSION=%s\n' "$_pba_ver"
        printf 'UPSTREAM_TAG=v1.0.0-test\n'
        printf 'UPSTREAM_REV=0123456789\n'
        printf 'ARCH=%s\n' "$_pba_arch"
        printf 'GO_VERSION=go1.24.0\n'
        printf 'PSIPHON_PROBE_SHA256=%s\n' "$_pba_probe_sha"
        printf 'BUILD_DATE=2026-01-01T00:00:00Z\n'
    } > "$_pba_root/manifest"

    chmod 644 "$_pba_root/etc/psiphon/settings.conf" \
        "$_pba_root/etc/psiphon/psiphon.config.in" \
        "$_pba_root"/lib/*.sh \
        "$_pba_root/LICENSE" "$_pba_root/VERSION" "$_pba_root/manifest"
    chmod 755 "$_pba_root/bin/psiphon" "$_pba_root/sbin/psiphon-run" \
        "$_pba_root/sbin/psiphon-supervisor" "$_pba_root/sbin/psiphon-watchdog" \
        "$_pba_root/sbin/psiphon-watchdogd" \
        "$_pba_root/sbin/psiphon-check-youtube" \
        "$_pba_root/sbin/psiphon-check-gemini" \
        "$_pba_root/sbin/psiphon-check-custom" \
        "$_pba_root/sbin/psiphon-ndm" \
        "$_pba_root/sbin/psiphon-tunnel-core" \
        "$_pba_root/sbin/psiphon-probe" \
        "$_pba_root/etc/init.d/S99psiphon"

    mkdir -p "${_pba_out%/*}"
    COPYFILE_DISABLE=1 tar -czf "$_pba_out" -C "$_pba_build" "$_pba_name" || {
        rm -rf "$_pba_build"
        return 1
    }
    rm -rf "$_pba_build"
    return 0
}

p3_make_release() {
    _pmr_ver=$1
    _pmr_mode=${2:-working}
    _pmr_dir="$P3_RELEASE_DIR/v$_pmr_ver"
    mkdir -p "$_pmr_dir"
    for _pmr_arch in aarch64 armv7 mipsel mips; do
        p3_build_archive "$_pmr_ver" "$_pmr_arch" "$_pmr_mode" \
            "$_pmr_dir/psiphon-keenetic-${_pmr_ver}-${_pmr_arch}.tar.gz" || return 1
    done
    cp "$REPO_DIR/install.sh" "$_pmr_dir/install.sh" || return 1
    chmod 755 "$_pmr_dir/install.sh"
    printf '%s\n' "$_pmr_ver" > "$_pmr_dir/VERSION"
    : > "$_pmr_dir/SHA256SUMS"
    for _pmr_arch in aarch64 armv7 mipsel mips; do
        _pmr_base="psiphon-keenetic-${_pmr_ver}-${_pmr_arch}.tar.gz"
        _pmr_hash=$(p3_sha256_file "$_pmr_dir/$_pmr_base") || return 1
        printf '%s  %s\n' "$_pmr_hash" "$_pmr_base" >> "$_pmr_dir/SHA256SUMS"
    done
    _pmr_hash=$(p3_sha256_file "$_pmr_dir/install.sh") || return 1
    printf '%s  %s\n' "$_pmr_hash" "install.sh" >> "$_pmr_dir/SHA256SUMS"
    _pmr_hash=$(p3_sha256_file "$_pmr_dir/VERSION") || return 1
    printf '%s  %s\n' "$_pmr_hash" "VERSION" >> "$_pmr_dir/SHA256SUMS"
    return 0
}

p3_set_latest() {
    mkdir -p "$P3_RELEASE_DIR/latest"
    printf '%s\n' "$1" > "$P3_RELEASE_DIR/latest/VERSION"
}

p3_run_install() {
    "$TEST_SHELL_BIN" "$REPO_DIR/install.sh" "$@" < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

p3_run_install_piped() {
    "$TEST_SHELL_BIN" -s -- "$@" < "$REPO_DIR/install.sh" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

p3_run_cli() {
    "$TEST_SHELL_BIN" "$P3_CLI_PATH" "$@" < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

p3_run_cli_no_tty() {
    if ! ( : < /dev/tty ) 2>/dev/null; then
        "$TEST_SHELL_BIN" "$P3_CLI_PATH" "$@" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    elif [ -n "$P3_PERL" ]; then
        "$P3_PERL" -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127;' -- \
            "$TEST_SHELL_BIN" "$P3_CLI_PATH" "$@" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    elif [ -n "$P3_SETSID" ]; then
        "$P3_SETSID" "$TEST_SHELL_BIN" "$P3_CLI_PATH" "$@" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    else
        "$TEST_SHELL_BIN" "$P3_CLI_PATH" "$@" \
            < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    fi
    WD_RC=$?
    return 0
}

p3_prepare_cli_copy() {
    if [ ! -x "$P3_CLI" ]; then
        echo "p3_prepare_cli_copy: $P3_CLI is missing" >&2
        return 1
    fi
    cat "$P3_CLI" > "$ROOT/cli-copy" || return 1
    chmod 755 "$ROOT/cli-copy"
    P3_CLI_PATH="$ROOT/cli-copy"
}

p3_stop_service() {
    if [ -x "$P3_INIT" ]; then
        PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$BASE_PATH" \
            "$TEST_SHELL_BIN" "$P3_INIT" stop >/dev/null 2>&1 || true
    fi
}

p3_lib_entries() {
    if [ -d "$P3_LIB_DIR" ]; then
        ls -A "$P3_LIB_DIR" 2>/dev/null | sort | tr '\n' ' '
    fi
}

p3_pid_from_file() {
    _ppf_file=$1
    if [ -r "$_ppf_file" ]; then
        IFS= read -r _ppf_val < "$_ppf_file" || true
        printf '%s' "$_ppf_val"
    fi
}

p3_settings_value() {
    kv_get "$P3_SETTINGS" "$1"
}

p3_reset_installed_root() {
    # Fresh root + working 0.1.0 install, service running. Used by Phase 3
    # suites as a common baseline.
    p3_root_new
    p3_make_release 0.1.0 working
    p3_set_latest 0.1.0
    p3_run_install --version 0.1.0
    if [ "$WD_RC" -ne 0 ]; then
        echo "p3_reset_installed_root: baseline install failed rc=$WD_RC" >&2
        cat "$ROOT/out" >&2
        cat "$ROOT/err" >&2
    fi
    return 0
}

p3_assert_installed_links() {
    _pail_desc=$1
    _pail_ver=$2
    _pail_base="$P3_LIB_DIR/$_pail_ver"
    assert_symlink_to "$_pail_desc: /opt/bin/psiphon link" \
        "$P3_PREFIX/bin/psiphon" "$_pail_base/bin/psiphon"
    assert_symlink_to "$_pail_desc: psiphon-run link" \
        "$P3_PREFIX/sbin/psiphon-run" "$_pail_base/sbin/psiphon-run"
    assert_symlink_to "$_pail_desc: psiphon-supervisor link" \
        "$P3_PREFIX/sbin/psiphon-supervisor" "$_pail_base/sbin/psiphon-supervisor"
    assert_symlink_to "$_pail_desc: psiphon-watchdog link" \
        "$P3_PREFIX/sbin/psiphon-watchdog" "$_pail_base/sbin/psiphon-watchdog"
    assert_symlink_to "$_pail_desc: psiphon-watchdogd link" \
        "$P3_PREFIX/sbin/psiphon-watchdogd" "$_pail_base/sbin/psiphon-watchdogd"
    assert_symlink_to "$_pail_desc: psiphon-tunnel-core link" \
        "$P3_PREFIX/sbin/psiphon-tunnel-core" "$_pail_base/sbin/psiphon-tunnel-core"
    assert_symlink_to "$_pail_desc: init.d/S99psiphon link" \
        "$P3_INIT" "$_pail_base/etc/init.d/S99psiphon"
    assert_symlink_to "$_pail_desc: psiphon.config.in link" \
        "$P3_TEMPLATE" "$_pail_base/etc/psiphon/psiphon.config.in"
}

p3_assert_current_version() {
    _pacv_desc=$1
    _pacv_ver=$2
    if [ -f "$P3_CURRENT_FILE" ] && [ ! -L "$P3_CURRENT_FILE" ]; then
        pass "$_pacv_desc: current is a regular file"
    else
        fail "$_pacv_desc: current is a regular file ($P3_CURRENT_FILE)"
    fi
    assert_eq "$_pacv_desc: current version" "$_pacv_ver" \
        "$(cat "$P3_CURRENT_FILE" 2>/dev/null || true)"
    assert_file_mode "$_pacv_desc: current mode 644" "$P3_CURRENT_FILE" "-rw-r--r--"
}

p3_assert_active_layout() {
    _paal_desc=$1
    _paal_ver=$2
    _paal_dir="$P3_LIB_DIR/$_paal_ver"
    if [ -d "$_paal_dir" ]; then
        pass "$_paal_desc: version dir exists"
    else
        fail "$_paal_desc: version dir exists ($_paal_dir)"
    fi
    for _paal_rel in \
        bin/psiphon \
        sbin/psiphon-run \
        sbin/psiphon-supervisor \
        sbin/psiphon-watchdog \
        sbin/psiphon-watchdogd \
        sbin/psiphon-tunnel-core \
        sbin/psiphon-probe \
        etc/init.d/S99psiphon
    do
        if [ -x "$_paal_dir/$_paal_rel" ]; then
            pass "$_paal_desc: $_paal_rel executable"
        else
            fail "$_paal_desc: $_paal_rel executable"
        fi
    done
    for _paal_rel in \
        lib/ui.sh \
        lib/i18n.sh \
        lib/countries.sh \
        lib/tui.sh \
        lib/report.sh \
        lib/speedtest.sh \
        lib/notices.sh \
        etc/psiphon/settings.conf \
        etc/psiphon/psiphon.config.in \
        LICENSE \
        manifest \
        VERSION
    do
        if [ -f "$_paal_dir/$_paal_rel" ]; then
            pass "$_paal_desc: $_paal_rel present"
        else
            fail "$_paal_desc: $_paal_rel present"
        fi
    done
    assert_file_contains "$_paal_desc: manifest FORMAT_VERSION=1" \
        "$_paal_dir/manifest" "FORMAT_VERSION=1"
    assert_file_contains "$_paal_desc: manifest PACKAGE_VERSION" \
        "$_paal_dir/manifest" "PACKAGE_VERSION=$_paal_ver"
    assert_file_contains "$_paal_desc: manifest ARCH" \
        "$_paal_dir/manifest" "ARCH="
    assert_eq "$_paal_desc: VERSION file" "$_paal_ver" \
        "$(cat "$_paal_dir/VERSION" 2>/dev/null || true)"
}

p3_assert_no_temp_leftovers() {
    _pant_desc=$1
    _pant_left=""
    for _pant_p in "$ROOT"/tmp/psiphon-install.* "$ROOT"/tmp/psiphon-update.* \
        "$P3_LIB_DIR"/.staging.* "$P3_LIB_DIR"/.old.*
    do
        if [ -e "$_pant_p" ] || [ -L "$_pant_p" ]; then
            _pant_left="$_pant_left $_pant_p"
        fi
    done
    assert_eq "$_pant_desc: no temp/staging leftovers" "" "$_pant_left"
}

assert_symlink_to() {
    _ast_desc=$1
    _ast_path=$2
    _ast_expected=$3
    if [ ! -L "$_ast_path" ]; then
        fail "$_ast_desc (not a symlink: $_ast_path)"
        return 0
    fi
    _ast_actual=$(readlink "$_ast_path" 2>/dev/null || true)
    if [ "$_ast_actual" = "$_ast_expected" ]; then
        pass "$_ast_desc"
    else
        fail "$_ast_desc (expected [$_ast_expected], got [$_ast_actual])"
    fi
}

assert_path_gone() {
    _apg_desc=$1
    _apg_path=$2
    if [ ! -e "$_apg_path" ] && [ ! -L "$_apg_path" ]; then
        pass "$_apg_desc"
    else
        fail "$_apg_desc (unexpected $_apg_path)"
    fi
}

assert_service_running() {
    _asr_prefix=$1
    _asr_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _asr_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    if [ -n "$_asr_sup" ] && test_pid_alive "$_asr_sup"; then
        pass "$_asr_prefix: supervisor alive (PID $_asr_sup)"
    else
        fail "$_asr_prefix: supervisor alive (PID [$_asr_sup])"
    fi
    if [ -n "$_asr_cli" ] && test_pid_alive "$_asr_cli"; then
        pass "$_asr_prefix: client alive (PID $_asr_cli)"
    else
        fail "$_asr_prefix: client alive (PID [$_asr_cli])"
    fi
    _asr_state=$(kv_get "$P3_RUN_DIR/supervisor.state" state)
    _asr_exit=$(kv_get "$P3_RUN_DIR/supervisor.state" last_exit)
    assert_eq "$_asr_prefix: supervisor.state state=running" "running" "$_asr_state"
    assert_eq "$_asr_prefix: supervisor.state last_exit empty" "" "$_asr_exit"
}

assert_service_stopped() {
    _ass_prefix=$1
    _ass_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _ass_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    if [ -z "$_ass_sup" ] || ! test_pid_alive "$_ass_sup"; then
        pass "$_ass_prefix: supervisor stopped"
    else
        fail "$_ass_prefix: supervisor still alive (PID $_ass_sup)"
    fi
    if [ -z "$_ass_cli" ] || ! test_pid_alive "$_ass_cli"; then
        pass "$_ass_prefix: client stopped"
    else
        fail "$_ass_prefix: client still alive (PID $_ass_cli)"
    fi
}
