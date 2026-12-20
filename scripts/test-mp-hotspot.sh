#!/bin/sh
# Pure POSIX /bin/sh test harness for BananaLinux mp-hotspot.
# Exercises BananaLinux/system/rootfs/usr/libexec/banana/mp-hotspot using
# temporary patched copies and mocked binaries/sysfs/run/log fixtures without
# root and without touching BananaLinux/ or the host system.
set -eu

# On Windows Git Bash / MSYS2, ensure ln -s creates readable symlinks without
# requiring elevated privileges or Developer Mode.
case "$(uname -s 2>/dev/null || echo unknown)" in
    MINGW*|MSYS*|CYGWIN*)
        case "${MSYS:-}" in
            *winsymlinks:*) ;;
            '') MSYS="winsymlinks:lnk"; export MSYS ;;
            *)  MSYS="$MSYS winsymlinks:lnk"; export MSYS ;;
        esac
        ;;
esac

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
MP_HOTSPOT_SRC="${MP_HOTSPOT_SRC:-$REPO_ROOT/BananaLinux/system/rootfs/usr/libexec/banana/mp-hotspot}"
WIFI_SRC="${WIFI_SRC:-$REPO_ROOT/BananaLinux/system/rootfs/usr/libexec/banana/wifi}"
SLEEP_WIFI_SRC="${SLEEP_WIFI_SRC:-$REPO_ROOT/BananaLinux/system/rootfs/etc/banana/sleep.d/10-wifi}"

if [ ! -r "$MP_HOTSPOT_SRC" ]; then
    printf 'ERROR: mp-hotspot not found at %s\n' "$MP_HOTSPOT_SRC" >&2
    exit 2
fi
if [ ! -r "$WIFI_SRC" ]; then
    printf 'ERROR: wifi not found at %s\n' "$WIFI_SRC" >&2
    exit 2
fi
if [ ! -r "$SLEEP_WIFI_SRC" ]; then
    printf 'ERROR: 10-wifi not found at %s\n' "$SLEEP_WIFI_SRC" >&2
    exit 2
fi

# Verify mp-hotspot, wifi, and 10-wifi themselves have valid POSIX sh syntax before testing.
sh -n "$MP_HOTSPOT_SRC"
sh -n "$WIFI_SRC"
sh -n "$SLEEP_WIFI_SRC"

ORIG_PATH=$PATH
REAL_SLEEP=$(command -v sleep)
BASE_TMP=${TMPDIR:-/tmp}
BASE_TMP=${BASE_TMP%/}
TMP_ROOT=$(mktemp -d "$BASE_TMP/test-mp-hotspot.XXXXXX")
ALL_DAEMON_PIDS="$TMP_ROOT/all_daemon.pids"
: > "$ALL_DAEMON_PIDS"

kill_pid() {
    p=${1:-}
    case "$p" in
        ''|*[!0-9]*) return 0 ;;
    esac
    if kill -0 "$p" 2>/dev/null; then
        kill "$p" 2>/dev/null || :
        for _ in 1 2 3 4 5; do
            kill -0 "$p" 2>/dev/null || break
            "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        done
        kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null || :
    fi
}

kill_pid_file() {
    pf=$1
    [ -f "$pf" ] || return 0
    while IFS= read -r p || [ -n "$p" ]; do
        kill_pid "$p"
    done < "$pf"
    rm -f "$pf"
}

kill_case_daemons() {
    for pf in \
        "$MOCK_RUN/udhcpd.pid" \
        "$MOCK_RUN/hostapd.pid" \
        "$MOCK_RUN/wpa.pid" \
        "$MOCK_RUN/udhcpc.pid" \
        "$MOCK_RUN_BASE/wpa.pid" \
        "$CASE_DIR/stray_hostapd.pid" \
        "$CASE_DIR/daemon.pids"; do
        kill_pid_file "$pf"
    done
}

cleanup() {
    kill_pid_file "$ALL_DAEMON_PIDS"
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

fail() {
    printf 'ASSERTION FAILED: %s\n' "$1" >&2
    exit 1
}

assert_file_has_line() {
    file=$1
    line=$2
    grep -Fxq "$line" "$file" 2>/dev/null \
        || fail "expected line '$line' in $file (actual content: $(cat "$file" 2>/dev/null || echo '<missing>'))"
}

assert_file_lacks_pattern() {
    file=$1
    pat=$2
    if grep -q "$pat" "$file" 2>/dev/null; then
        fail "expected $file NOT to match '$pat'"
    fi
}

# Prepare an isolated fixture root, mock bin/ on PATH, and patched temp copies
# of mp-hotspot (executable + sourceable library without the top-level CLI case).
setup_case() {
    case_name=$1
    CASE_DIR="$TMP_ROOT/$case_name"
    MOCK_ROOT="$CASE_DIR/root"
    MOCK_SYS="$CASE_DIR/sys"
    MOCK_RUN_BASE="$CASE_DIR/run"
    MOCK_RUN="$MOCK_RUN_BASE/mp-hotspot"
    MOCK_CTRL="$MOCK_RUN_BASE/wpa_supplicant"
    MOCK_DATA="$CASE_DIR/data"
    MOCK_LOG_DIR="$MOCK_DATA/logs"
    MOCK_WIFI="$CASE_DIR/libexec/wifi"
    MOCK_BIN="$MOCK_ROOT/usr/sbin"
    MOCK_LOGS="$CASE_DIR/mock-logs"
    PATCHED_RUN="$CASE_DIR/mp-hotspot"
    PATCHED_LIB="$CASE_DIR/mp-hotspot.lib"
    PATCHED_WIFI="$CASE_DIR/wifi"
    PATCHED_SLEEP_WIFI="$CASE_DIR/10-wifi"

    mkdir -p \
        "$MOCK_SYS/class/net/wlan0" \
        "$MOCK_RUN_BASE" \
        "$MOCK_CTRL" \
        "$MOCK_LOG_DIR" \
        "$CASE_DIR/libexec" \
        "$MOCK_ROOT/usr/sbin" \
        "$MOCK_ROOT/sbin" \
        "$MOCK_ROOT/usr/bin" \
        "$MOCK_ROOT/bin" \
        "$MOCK_ROOT/data/banana/mp/bin" \
        "$MOCK_ROOT/usr/share/udhcpc" \
        "$MOCK_LOGS"

    : > "$CASE_DIR/daemon.pids"
    : > "$MOCK_LOGS/events.log"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"

    # Patch hardcoded system paths and find_bin() search dirs into temporary copies only.
    tr -d '\r' < "$MP_HOTSPOT_SRC" | sed \
        -e "s|for d in /usr/sbin /sbin /usr/bin /bin /data/banana/mp/bin; do|for d in $MOCK_ROOT/usr/sbin $MOCK_ROOT/sbin $MOCK_ROOT/usr/bin $MOCK_ROOT/bin $MOCK_ROOT/data/banana/mp/bin; do|" \
        -e "s|/data/banana/mp/bin/busybox-udhcpd|$MOCK_ROOT/data/banana/mp/bin/busybox-udhcpd|g" \
        -e "s|/data/banana/logs|$MOCK_LOG_DIR|g" \
        -e "s|/data/banana/wifi.conf|$MOCK_DATA/wifi.conf|g" \
        -e "s|/data/banana/settings.conf|$MOCK_DATA/settings.conf|g" \
        -e "s|/run/banana/mp-hotspot|$MOCK_RUN|g" \
        -e "s|/run/banana/wpa.pid|$MOCK_RUN_BASE/wpa.pid|g" \
        -e "s|/run/wpa_supplicant|$MOCK_CTRL|g" \
        -e "s|/sys/|$MOCK_SYS/|g" \
        -e "s|/usr/libexec/banana/wifi|$MOCK_WIFI|g" \
        -e "s|/usr/share/udhcpc/default.script|$MOCK_ROOT/usr/share/udhcpc/default.script|g" \
        -e "s|/tmp/mp-hotspot.log|$MOCK_LOG_DIR/mp-hotspot-fallback.log|g" \
        > "$PATCHED_RUN"
    chmod +x "$PATCHED_RUN"

    awk '/^case /{exit} {print}' "$PATCHED_RUN" > "$PATCHED_LIB"

    # Patch wifi script into a temporary copy for Test 9.
    tr -d '\r' < "$WIFI_SRC" | sed \
        -e "s|/usr/libexec/banana/mp-hotspot|$PATCHED_RUN|g" \
        -e "s|/usr/libexec/banana/wifi|$PATCHED_WIFI|g" \
        -e "s|/run/banana|$MOCK_RUN_BASE|g" \
        -e "s|/run/wpa_supplicant|$MOCK_CTRL|g" \
        -e "s|/data/banana/wifi.conf|$MOCK_DATA/wifi.conf|g" \
        -e "s|/data/banana/logs/sleep.log|$MOCK_LOG_DIR/sleep.log|g" \
        -e "s|/sys/|$MOCK_SYS/|g" \
        > "$PATCHED_WIFI"
    chmod +x "$PATCHED_WIFI"

    # Patch sleep.d/10-wifi script into a temporary copy for Test 10.
    tr -d '\r' < "$SLEEP_WIFI_SRC" | sed \
        -e "s|/usr/libexec/banana/mp-hotspot|$PATCHED_RUN|g" \
        -e "s|/usr/libexec/banana/wifi|$MOCK_WIFI|g" \
        -e "s|/run/banana|$MOCK_RUN_BASE|g" \
        -e "s|/sys/|$MOCK_SYS/|g" \
        > "$PATCHED_SLEEP_WIFI"
    chmod +x "$PATCHED_SLEEP_WIFI"

    # Mock wifi helper invoked by mp-hotspot
    cat > "$MOCK_WIFI" <<EOF
#!/bin/sh
printf 'wifi %s\n' "\$*" >> "$MOCK_LOGS/wifi.log"
printf 'wifi %s\n' "\$*" >> "$MOCK_LOGS/events.log"
case "\${1:-}" in
    down)
        rm -f "$MOCK_RUN_BASE/wpa.pid"
        if [ -f "$CASE_DIR/block_wifi_down" ]; then
            bw_i=0
            while [ ! -f "$CASE_DIR/release_wifi_down" ] && [ "\$bw_i" -lt 200 ]; do
                "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
                bw_i=\$((bw_i + 1))
            done
        fi
        ;;
    up)
        printf '%s\n' "99999" > "$MOCK_RUN_BASE/wpa.pid"
        ;;
esac
exit 0
EOF
    chmod +x "$MOCK_WIFI"

    # Mock sleep (short real sleep when real_sleep_sec is set, instant otherwise)
    cat > "$MOCK_BIN/sleep" <<EOF
#!/bin/sh
printf 'sleep %s\n' "\$*" >> "$MOCK_LOGS/sleep.log"
if [ -r "$CASE_DIR/real_sleep_sec" ]; then
    sec=\$(cat "$CASE_DIR/real_sleep_sec")
    if [ -n "\$sec" ] && [ "\$sec" != "0" ]; then
        "$REAL_SLEEP" "\$sec" 2>/dev/null || "$REAL_SLEEP" 1
    fi
fi
exit 0
EOF

    # Mock ip
    cat > "$MOCK_BIN/ip" <<EOF
#!/bin/sh
printf 'ip %s\n' "\$*" >> "$MOCK_LOGS/ip.log"
printf 'ip %s\n' "\$*" >> "$MOCK_LOGS/events.log"
if [ "\${1:-}" = "-4" ] && [ "\${2:-}" = "-o" ] && [ "\${3:-}" = "addr" ] && [ "\${4:-}" = "show" ]; then
    if [ -r "$CASE_DIR/wlan0_ip" ]; then
        cur_ip=\$(cat "$CASE_DIR/wlan0_ip")
        if [ -n "\$cur_ip" ]; then
            printf '3: wlan0    inet %s/24 brd 10.42.0.255 scope global wlan0\\       valid_lft forever preferred_lft forever\n' "\$cur_ip"
        fi
    fi
    exit 0
fi
if [ "\${1:-}" = "addr" ] && [ "\${2:-}" = "flush" ]; then
    rm -f "$CASE_DIR/wlan0_ip"
    exit 0
fi
exit 0
EOF

    # Mock iw
    cat > "$MOCK_BIN/iw" <<EOF
#!/bin/sh
printf 'iw %s\n' "\$*" >> "$MOCK_LOGS/iw.log"
printf 'iw %s\n' "\$*" >> "$MOCK_LOGS/events.log"
if [ "\${1:-}" = "dev" ] && [ "\${2:-}" = "wlan0" ] && [ "\${3:-}" = "scan" ]; then
    printf 'iw %s\n' "\$*" >> "$MOCK_LOGS/iw_scan.log"
    scnt=0
    if [ -r "$CASE_DIR/iw_scan_count" ]; then
        scnt=\$(cat "$CASE_DIR/iw_scan_count")
    fi
    scnt=\$((scnt + 1))
    printf '%s\n' "\$scnt" > "$CASE_DIR/iw_scan_count"
    if [ -r "$CASE_DIR/iw_scan_match_on" ]; then
        match_on=\$(cat "$CASE_DIR/iw_scan_match_on")
        if [ "\$scnt" -eq "\$match_on" ]; then
            printf 'BSS 02:00:00:00:00:10(on wlan0)\n\tfreq: 5745\n\tSSID: BananaDS-MP\n'
            exit 0
        fi
    fi
    if [ -r "$CASE_DIR/iw_scan_output" ]; then
        cat "$CASE_DIR/iw_scan_output"
    fi
    if [ -r "$CASE_DIR/iw_scan_rc" ]; then
        exit "\$(cat "$CASE_DIR/iw_scan_rc")"
    fi
fi
exit 0
EOF

    # Mock modprobe
    cat > "$MOCK_BIN/modprobe" <<EOF
#!/bin/sh
printf 'modprobe %s\n' "\$*" >> "$MOCK_LOGS/modprobe.log"
exit 0
EOF

    # Mock hostapd
    cat > "$MOCK_BIN/hostapd" <<EOF
#!/bin/sh
conf=\${1:-}
printf 'hostapd %s\n' "\$*" >> "$MOCK_LOGS/hostapd.log"
printf 'hostapd %s\n' "\$*" >> "$MOCK_LOGS/events.log"

cnt=0
if [ -r "$CASE_DIR/hostapd_count" ]; then
    cnt=\$(cat "$CASE_DIR/hostapd_count")
fi
cnt=\$((cnt + 1))
printf '%s\n' "\$cnt" > "$CASE_DIR/hostapd_count"

if [ -r "$MOCK_LOGS/ip.log" ]; then
    cp "$MOCK_LOGS/ip.log" "$CASE_DIR/ip_before_hostapd_\${cnt}.log"
    if grep -E '^ip (link set wlan0 up|addr (add|replace))' "$MOCK_LOGS/ip.log" >/dev/null 2>&1; then
        grep -E '^ip (link set wlan0 up|addr (add|replace))' "$MOCK_LOGS/ip.log" >> "$CASE_DIR/premature_ip_detected"
    fi
else
    : > "$CASE_DIR/ip_before_hostapd_\${cnt}.log"
fi

if [ -n "\$conf" ] && [ -r "\$conf" ]; then
    cp "\$conf" "$CASE_DIR/hostapd_attempt_\${cnt}.conf"
fi

mode="ok"
if [ -r "$CASE_DIR/hostapd_mode" ]; then
    mode=\$(cat "$CASE_DIR/hostapd_mode")
fi

case "\$mode" in
    fail_all)
        printf 'wlan0: INTERFACE-DISABLED\n'
        exit 1
        ;;
    fallback_5g)
        if [ -n "\$conf" ] && grep -Fxq 'hw_mode=a' "\$conf" 2>/dev/null; then
            printf 'wlan0: INTERFACE-DISABLED\n'
            exit 1
        fi
        printf 'wlan0: AP-ENABLED\n'
        printf '%s\n' "\$\$" >> "$CASE_DIR/daemon.pids"
        printf '%s\n' "\$\$" >> "$ALL_DAEMON_PIDS"
        exec "$REAL_SLEEP" 300 </dev/null >/dev/null 2>&1
        ;;
    hang)
        printf 'wlan0: starting (waiting for cancel)\n'
        printf '%s\n' "\$\$" >> "$CASE_DIR/daemon.pids"
        printf '%s\n' "\$\$" >> "$ALL_DAEMON_PIDS"
        exec "$REAL_SLEEP" 300 </dev/null >/dev/null 2>&1
        ;;
    *)
        printf 'wlan0: AP-ENABLED\n'
        printf '%s\n' "\$\$" >> "$CASE_DIR/daemon.pids"
        printf '%s\n' "\$\$" >> "$ALL_DAEMON_PIDS"
        exec "$REAL_SLEEP" 300 </dev/null >/dev/null 2>&1
        ;;
esac
EOF

    # Mock udhcpd
    cat > "$MOCK_BIN/udhcpd" <<EOF
#!/bin/sh
printf 'udhcpd %s\n' "\$*" >> "$MOCK_LOGS/udhcpd.log"
printf 'udhcpd %s\n' "\$*" >> "$MOCK_LOGS/events.log"
printf 'udhcpd: started\n'
printf '%s\n' "\$\$" >> "$CASE_DIR/daemon.pids"
printf '%s\n' "\$\$" >> "$ALL_DAEMON_PIDS"
exec "$REAL_SLEEP" 300 </dev/null >/dev/null 2>&1
EOF

    # Mock wpa_supplicant
    cat > "$MOCK_BIN/wpa_supplicant" <<EOF
#!/bin/sh
printf 'wpa_supplicant %s\n' "\$*" >> "$MOCK_LOGS/wpa_supplicant.log"
printf 'wpa_supplicant %s\n' "\$*" >> "$MOCK_LOGS/events.log"
mode="ok"
if [ -r "$CASE_DIR/wpa_mode" ]; then
    mode=\$(cat "$CASE_DIR/wpa_mode")
fi
if [ "\$mode" = "fail" ]; then
    printf 'wlan0: mock wpa_supplicant failed\n' >&2
    exit 1
fi
if [ -f "$CASE_DIR/wpa_guard_no_ap" ]; then
    ap_alive=0
    for pf in "$MOCK_RUN/hostapd.pid" "$CASE_DIR/stray_hostapd.pid"; do
        if [ -f "\$pf" ]; then
            hp=\$(cat "\$pf" 2>/dev/null || true)
            case "\$hp" in
                ''|*[!0-9]*) ;;
                *) kill -0 "\$hp" 2>/dev/null && ap_alive=1 ;;
            esac
        fi
    done
    if [ "\$ap_alive" = 1 ] || [ -d "$MOCK_RUN" ] || ! grep -Fxq 'iw dev wlan0 set type managed' "$MOCK_LOGS/iw.log" 2>/dev/null; then
        printf 'nl80211: kernel reports: Match already configured\n' >&2
        exit 139
    fi
fi
pidfile=""
while [ "\$#" -gt 0 ]; do
    if [ "\$1" = "-P" ] && [ "\$#" -ge 2 ]; then
        pidfile=\$2
        shift 2
        continue
    fi
    shift
done
"$REAL_SLEEP" 300 </dev/null >/dev/null 2>&1 &
bg_pid=\$!
if [ -n "\$pidfile" ]; then
    printf '%s\n' "\$bg_pid" > "\$pidfile"
fi
printf '%s\n' "\$bg_pid" >> "$CASE_DIR/daemon.pids"
printf '%s\n' "\$bg_pid" >> "$ALL_DAEMON_PIDS"
exit 0
EOF

    # Mock wpa_cli
    cat > "$MOCK_BIN/wpa_cli" <<EOF
#!/bin/sh
printf 'wpa_cli %s\n' "\$*" >> "$MOCK_LOGS/wpa_cli.log"
for arg in "\$@"; do
    if [ "\$arg" = "ping" ]; then
        for pf in "$MOCK_RUN/wpa.pid" "$MOCK_RUN_BASE/wpa.pid"; do
            if [ -f "\$pf" ]; then
                p=\$(cat "\$pf" 2>/dev/null || true)
                case "\$p" in
                    ''|*[!0-9]*) ;;
                    *)
                        if kill -0 "\$p" 2>/dev/null; then
                            printf 'PONG\n'
                            exit 0
                        fi
                        ;;
                esac
            fi
        done
        exit 1
    fi
done
state="COMPLETED"
freq="5745"
if [ -r "$CASE_DIR/wpa_cli_state" ]; then
    state=\$(cat "$CASE_DIR/wpa_cli_state")
fi
if [ -r "$CASE_DIR/wpa_cli_freq" ]; then
    freq=\$(cat "$CASE_DIR/wpa_cli_freq")
fi
printf 'wpa_state=%s\n' "\$state"
if [ -n "\$freq" ]; then
    printf 'freq=%s\n' "\$freq"
fi
exit 0
EOF

    # Mock flock (tracks wifi.lock fd 9 state for lock-order assertions)
    cat > "$MOCK_BIN/flock" <<EOF
#!/bin/sh
printf 'flock %s\n' "\$*" >> "$MOCK_LOGS/flock.log"
printf 'flock %s\n' "\$*" >> "$MOCK_LOGS/events.log"
if [ "\${1:-}" = "-u" ] && [ "\${2:-}" = "9" ]; then
    rm -f "$CASE_DIR/wifi_lock_held"
elif [ "\${1:-}" = "9" ] || { [ "\${1:-}" = "-w" ] && [ "\${3:-}" = "9" ]; }; then
    if [ -f "$CASE_DIR/spawn_hotspot_on_lock9" ]; then
        rm -f "$CASE_DIR/spawn_hotspot_on_lock9"
        mkdir -p "$MOCK_RUN"
    fi
    : > "$CASE_DIR/wifi_lock_held"
fi
exit 0
EOF

    # Mock pidof (checks fixture pidfiles)
    cat > "$MOCK_BIN/pidof" <<EOF
#!/bin/sh
name=\${1:-}
out=""
case "\$name" in
    hostapd)
        pfs="$MOCK_RUN/hostapd.pid $CASE_DIR/stray_hostapd.pid"
        ;;
    wpa_supplicant)
        pfs="$MOCK_RUN/wpa.pid $MOCK_RUN_BASE/wpa.pid"
        ;;
    *)
        exit 1
        ;;
esac
for pf in \$pfs; do
    [ -f "\$pf" ] || continue
    p=\$(cat "\$pf" 2>/dev/null || true)
    case "\$p" in
        ''|*[!0-9]*) continue ;;
    esac
    if kill -0 "\$p" 2>/dev/null; then
        case " \$out " in
            *" \$p "*) ;;
            *) out="\${out:+\$out }\$p" ;;
        esac
    fi
done
if [ -n "\$out" ]; then
    printf '%s\n' "\$out"
    exit 0
fi
exit 1
EOF

    # Mock killall (kills fixture mock hostapd / wpa_supplicant pids)
    cat > "$MOCK_BIN/killall" <<EOF
#!/bin/sh
sig=""
case "\${1:-}" in
    -*)
        sig=\$1
        shift
        ;;
esac
name=\${1:-}
case "\$name" in
    hostapd)
        pfs="$MOCK_RUN/hostapd.pid $CASE_DIR/stray_hostapd.pid"
        ;;
    wpa_supplicant)
        pfs="$MOCK_RUN/wpa.pid $MOCK_RUN_BASE/wpa.pid"
        ;;
    *)
        exit 1
        ;;
esac
found=0
for pf in \$pfs; do
    [ -f "\$pf" ] || continue
    p=\$(cat "\$pf" 2>/dev/null || true)
    case "\$p" in
        ''|*[!0-9]*) continue ;;
    esac
    if kill -0 "\$p" 2>/dev/null; then
        found=1
        if [ -n "\$sig" ]; then
            kill "\$sig" "\$p" 2>/dev/null || :
        else
            kill "\$p" 2>/dev/null || :
        fi
    fi
done
[ "\$found" -eq 1 ] && exit 0
exit 1
EOF

    # Mock udhcpc
    cat > "$MOCK_BIN/udhcpc" <<EOF
#!/bin/sh
printf 'udhcpc %s\n' "\$*" >> "$MOCK_LOGS/udhcpc.log"
printf 'udhcpc %s\n' "\$*" >> "$MOCK_LOGS/events.log"
assign_ip="10.42.0.23"
if [ -r "$CASE_DIR/udhcpc_ip" ]; then
    assign_ip=\$(cat "$CASE_DIR/udhcpc_ip")
fi
printf '%s\n' "\$assign_ip" > "$CASE_DIR/wlan0_ip"
exit 0
EOF

    chmod +x \
        "$MOCK_BIN/sleep" \
        "$MOCK_BIN/ip" \
        "$MOCK_BIN/iw" \
        "$MOCK_BIN/modprobe" \
        "$MOCK_BIN/hostapd" \
        "$MOCK_BIN/udhcpd" \
        "$MOCK_BIN/wpa_supplicant" \
        "$MOCK_BIN/wpa_cli" \
        "$MOCK_BIN/udhcpc" \
        "$MOCK_BIN/flock" \
        "$MOCK_BIN/pidof" \
        "$MOCK_BIN/killall"

    PATH="$MOCK_BIN:$ORIG_PATH"
    export PATH
}

# ------------------------------------------------------------------------------
# Test 1: 5 GHz primary AP config & no premature IP before AP-ENABLED
# ------------------------------------------------------------------------------
test_host_up_5g_primary() {
    setup_case "test1_host_up_5g"

    stdout_file="$CASE_DIR/host-up.out"
    stderr_file="$CASE_DIR/host-up.err"

    rc=0
    sh "$PATCHED_RUN" host-up >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "host-up failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    # Verify NO premature ip link up / ip addr add / ip addr replace before AP-ENABLED.
    if [ -s "$CASE_DIR/premature_ip_detected" ]; then
        fail "premature ip commands ran before AP-ENABLED: $(cat "$CASE_DIR/premature_ip_detected")"
    fi
    assert_file_has_line "$CASE_DIR/ip_before_hostapd_1.log" "ip link set wlan0 down"
    assert_file_has_line "$CASE_DIR/ip_before_hostapd_1.log" "ip addr flush dev wlan0"
    printf 'Sub-check 1a ok: no ip link up or ip addr add/replace before AP-ENABLED\n'

    # Verify 5 GHz primary hostapd.conf settings.
    conf="$MOCK_RUN/hostapd.conf"
    [ -r "$conf" ] || fail "missing $conf"
    for expected in \
        "country_code=US" \
        "hw_mode=a" \
        "channel=149" \
        "ieee80211d=1" \
        "ieee80211n=1" \
        "ieee80211ac=1" \
        "vht_oper_chwidth=0" \
        "wmm_enabled=1" \
        "uapsd_advertisement_enabled=0" \
        "beacon_int=100" \
        "dtim_period=1" \
        "disassoc_low_ack=0" \
        "ap_max_inactivity=300" \
        "max_num_sta=8"; do
        assert_file_has_line "$conf" "$expected"
    done
    printf 'Sub-check 1b ok: 5 GHz hostapd.conf contains all required settings\n'

    # Verify post-AP-ENABLED network configuration & power_save off.
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip link set wlan0 up"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip addr replace 10.42.0.1/24 dev wlan0"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip route replace 255.255.255.255 dev wlan0"
    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set power_save off"
    grep -q '^udhcpd -f -a 200 ' "$MOCK_LOGS/udhcpd.log" \
        || fail "expected udhcpd started with -f -a 200 (got: $(cat "$MOCK_LOGS/udhcpd.log" 2>/dev/null || true))"
    printf 'Sub-check 1c ok: post-AP-ENABLED ip addr/route, iw power_save off, and udhcpd verified\n'

    # Verify state file, stdout, and PROGRESS lines on stderr.
    state="$MOCK_RUN/state"
    [ -r "$state" ] || fail "missing $state"
    assert_file_has_line "$state" "role=host"
    assert_file_has_line "$state" "band=5g"
    assert_file_has_line "$state" "channel=149"
    assert_file_has_line "$state" "ip=10.42.0.1"

    out_ip=$(tr -d '\r\n' < "$stdout_file")
    [ "$out_ip" = "10.42.0.1" ] || fail "expected stdout '10.42.0.1', got '$out_ip'"
    grep -q '^PROGRESS:' "$stderr_file" || fail "expected PROGRESS: lines on stderr (got: $(cat "$stderr_file"))"
    printf 'Sub-check 1d ok: state file (role=host band=5g ch=149 ip=10.42.0.1), stdout, and PROGRESS verified\n'

    kill_case_daemons
}

# ------------------------------------------------------------------------------
# Test 2: Automatic 2.4 GHz fallback when 5 GHz fails
# ------------------------------------------------------------------------------
test_host_up_2g_fallback() {
    setup_case "test2_host_up_2g_fallback"
    printf 'fallback_5g\n' > "$CASE_DIR/hostapd_mode"

    stdout_file="$CASE_DIR/host-up.out"
    stderr_file="$CASE_DIR/host-up.err"

    rc=0
    sh "$PATCHED_RUN" host-up >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "host-up 2.4 GHz fallback failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    # Verify 2 hostapd attempts happened and NO premature ip addr/up before 2.4 GHz AP-ENABLED.
    cnt=$(cat "$CASE_DIR/hostapd_count" 2>/dev/null || echo 0)
    [ "$cnt" -eq 2 ] || fail "expected 2 hostapd attempts (5g then 2g), got $cnt"
    if [ -s "$CASE_DIR/premature_ip_detected" ]; then
        fail "premature ip commands ran before 2.4 GHz AP-ENABLED: $(cat "$CASE_DIR/premature_ip_detected")"
    fi
    down_before_2g=$(grep -c '^ip link set wlan0 down$' "$CASE_DIR/ip_before_hostapd_2.log" || true)
    [ "$down_before_2g" -ge 2 ] || fail "expected wlan0 reset down between 5 GHz and 2.4 GHz attempts (count=$down_before_2g)"
    printf 'Sub-check 2a ok: reset wlan0 down between attempts and no premature ip before 2.4 GHz AP-ENABLED\n'

    # Verify attempt 1 was 5 GHz and final/attempt 2 hostapd.conf is 2.4 GHz without VHT/AC.
    assert_file_has_line "$CASE_DIR/hostapd_attempt_1.conf" "hw_mode=a"
    conf="$MOCK_RUN/hostapd.conf"
    assert_file_has_line "$conf" "hw_mode=g"
    assert_file_has_line "$conf" "channel=6"
    assert_file_has_line "$conf" "ieee80211n=1"
    assert_file_lacks_pattern "$conf" "ieee80211ac"
    assert_file_lacks_pattern "$conf" "vht_oper_chwidth"
    printf 'Sub-check 2b ok: 2.4 GHz hostapd.conf has hw_mode=g, channel=6, ieee80211n=1, and no AC/VHT\n'

    # Verify state file, fallback PROGRESS message, and post-AP-ENABLED IP setup.
    state="$MOCK_RUN/state"
    assert_file_has_line "$state" "role=host"
    assert_file_has_line "$state" "band=2g"
    assert_file_has_line "$state" "channel=6"
    assert_file_has_line "$state" "ip=10.42.0.1"
    grep -q '^PROGRESS:.*falling back to 2\.4 GHz' "$stderr_file" \
        || fail "expected 2.4 GHz fallback PROGRESS message on stderr (got: $(cat "$stderr_file"))"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip addr replace 10.42.0.1/24 dev wlan0"
    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set power_save off"
    printf 'Sub-check 2c ok: state (role=host band=2g ch=6) and fallback PROGRESS verified\n'

    kill_case_daemons
}

# ------------------------------------------------------------------------------
# Test 3: chan_to_freq() unit checks + join-up dual-band scan_freq
# ------------------------------------------------------------------------------
test_chan_to_freq_and_join_up() {
    setup_case "test3_join_up"
    # shellcheck source=/dev/null
    . "$PATCHED_LIB"

    # Sub-check 3a: chan_to_freq valid and invalid inputs.
    for pair in 1:2412 6:2437 11:2462 14:2484 36:5180 149:5745; do
        ch=${pair%%:*}
        want=${pair#*:}
        rc=0
        got=$(chan_to_freq "$ch") || rc=$?
        [ "$rc" -eq 0 ] || fail "chan_to_freq $ch returned rc=$rc"
        [ "$got" = "$want" ] || fail "chan_to_freq $ch: expected $want, got '$got'"
    done

    for bad in "" 0 15 35 197 abc -1; do
        rc=0
        out=$(chan_to_freq "$bad" 2>/dev/null) || rc=$?
        [ "$rc" -ne 0 ] || fail "chan_to_freq '$bad' unexpectedly succeeded with '$out'"
    done
    printf 'Sub-check 3a ok: chan_to_freq valid (1,6,11,14,36,149) and invalid channels verified\n'

    # Sub-check 3b: join-up 10 with default channels (149 -> 5745, 6 -> 2437).
    printf 'COMPLETED\n' > "$CASE_DIR/wpa_cli_state"
    printf '5745\n' > "$CASE_DIR/wpa_cli_freq"
    printf '10.42.0.23\n' > "$CASE_DIR/udhcpc_ip"

    stdout_file="$CASE_DIR/join-up-default.out"
    stderr_file="$CASE_DIR/join-up-default.err"
    rc=0
    sh "$PATCHED_RUN" join-up 10 >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "join-up 10 failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    wconf="$MOCK_RUN/wpa-join.conf"
    [ -r "$wconf" ] || fail "missing $wconf"
    assert_file_has_line "$wconf" "country=US"
    assert_file_has_line "$wconf" "ap_scan=1"
    assert_file_has_line "$wconf" "disable_scan_offload=1"
    grep -Fq 'scan_freq=5745 2437' "$wconf" || fail "expected scan_freq=5745 2437 in $wconf"
    grep -Fq 'bgscan=""' "$wconf" || fail 'expected bgscan="" in wpa-join.conf'

    ps_cnt=$(grep -c '^iw dev wlan0 set power_save off$' "$MOCK_LOGS/iw.log" || true)
    [ "$ps_cnt" -ge 2 ] || fail "expected 'iw dev wlan0 set power_save off' >= 2 times, got $ps_cnt"
    # Verify one power_save off happened before wpa_supplicant and one after udhcpc.
    before_wpa=$(awk '/^wpa_supplicant /{exit} /^iw dev wlan0 set power_save off$/{c++} END{print c+0}' "$MOCK_LOGS/events.log")
    after_dhcp=$(awk '/^udhcpc /{seen=1; next} seen && /^iw dev wlan0 set power_save off$/{c++} END{print c+0}' "$MOCK_LOGS/events.log")
    [ "$before_wpa" -ge 1 ] || fail "expected iw power_save off before wpa_supplicant"
    [ "$after_dhcp" -ge 1 ] || fail "expected iw power_save off after connect/udhcpc"

    state="$MOCK_RUN/state"
    assert_file_has_line "$state" "role=join"
    assert_file_has_line "$state" "ip=10.42.0.23"
    assert_file_has_line "$state" "band=5g"
    assert_file_has_line "$state" "channel=149"

    out_ip=$(tr -d '\r\n' < "$stdout_file")
    [ "$out_ip" = "10.42.0.23" ] || fail "expected join-up stdout '10.42.0.23', got '$out_ip'"
    printf 'Sub-check 3b ok: join-up default scan_freq=5745 2437, power_save off before+after, role=join, ip=10.42.0.23\n'

    kill_case_daemons

    # Sub-check 3c: join-up with MP_HOTSPOT_CHAN_5G=36 -> scan_freq=5180 2437.
    printf '5180\n' > "$CASE_DIR/wpa_cli_freq"
    stdout_file="$CASE_DIR/join-up-ch36.out"
    stderr_file="$CASE_DIR/join-up-ch36.err"
    rc=0
    MP_HOTSPOT_CHAN_5G=36 sh "$PATCHED_RUN" join-up 10 >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "join-up (MP_HOTSPOT_CHAN_5G=36) failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    grep -Fq 'scan_freq=5180 2437' "$MOCK_RUN/wpa-join.conf" \
        || fail "expected scan_freq=5180 2437 with MP_HOTSPOT_CHAN_5G=36"
    assert_file_has_line "$MOCK_RUN/state" "role=join"
    assert_file_has_line "$MOCK_RUN/state" "channel=36"
    out_ip=$(tr -d '\r\n' < "$stdout_file")
    [ "$out_ip" = "10.42.0.23" ] || fail "expected join-up (ch36) stdout '10.42.0.23', got '$out_ip'"
    printf 'Sub-check 3c ok: MP_HOTSPOT_CHAN_5G=36 produced scan_freq=5180 2437 and role=join\n'

    kill_case_daemons
}

# ------------------------------------------------------------------------------
# Test 4: find_bin() prefers system paths over /data/banana/mp/bin
# ------------------------------------------------------------------------------
test_find_bin_precedence() {
    setup_case "test4_find_bin"
    # shellcheck source=/dev/null
    . "$PATCHED_LIB"

    # Use clean mock stubs in both system dirs and /data/banana/mp/bin.
    rm -f \
        "$MOCK_ROOT/usr/sbin/hostapd" \
        "$MOCK_ROOT/sbin/hostapd" \
        "$MOCK_ROOT/usr/bin/hostapd" \
        "$MOCK_ROOT/bin/hostapd" \
        "$MOCK_ROOT/data/banana/mp/bin/hostapd"

    printf '#!/bin/sh\nexit 0\n' > "$MOCK_ROOT/usr/sbin/hostapd"
    printf '#!/bin/sh\nexit 0\n' > "$MOCK_ROOT/data/banana/mp/bin/hostapd"
    chmod +x "$MOCK_ROOT/usr/sbin/hostapd" "$MOCK_ROOT/data/banana/mp/bin/hostapd"

    # Sub-check 4a: /usr/sbin/hostapd wins over /data/banana/mp/bin/hostapd.
    rc=0
    got=$(find_bin hostapd) || rc=$?
    [ "$rc" -eq 0 ] || fail "find_bin hostapd failed with rc=$rc"
    [ "$got" = "$MOCK_ROOT/usr/sbin/hostapd" ] \
        || fail "expected '$MOCK_ROOT/usr/sbin/hostapd', got '$got'"
    printf 'Sub-check 4a ok: /usr/sbin/hostapd preferred over /data/banana/mp/bin/hostapd\n'

    # Sub-check 4b: /usr/bin/hostapd also wins over /data/banana/mp/bin/hostapd.
    rm -f "$MOCK_ROOT/usr/sbin/hostapd"
    printf '#!/bin/sh\nexit 0\n' > "$MOCK_ROOT/usr/bin/hostapd"
    chmod +x "$MOCK_ROOT/usr/bin/hostapd"
    rc=0
    got=$(find_bin hostapd) || rc=$?
    [ "$rc" -eq 0 ] || fail "find_bin hostapd (usr/bin) failed with rc=$rc"
    [ "$got" = "$MOCK_ROOT/usr/bin/hostapd" ] \
        || fail "expected '$MOCK_ROOT/usr/bin/hostapd', got '$got'"
    printf 'Sub-check 4b ok: /usr/bin/hostapd preferred over /data/banana/mp/bin/hostapd\n'

    # Sub-check 4c: falls back to /data/banana/mp/bin/hostapd when absent from system paths.
    rm -f "$MOCK_ROOT/usr/bin/hostapd"
    rc=0
    got=$(find_bin hostapd) || rc=$?
    [ "$rc" -eq 0 ] || fail "find_bin hostapd (fallback) failed with rc=$rc"
    [ "$got" = "$MOCK_ROOT/data/banana/mp/bin/hostapd" ] \
        || fail "expected '$MOCK_ROOT/data/banana/mp/bin/hostapd', got '$got'"
    printf 'Sub-check 4c ok: fell back to /data/banana/mp/bin/hostapd when absent from system paths\n'

    # Sub-check 4d: returns non-zero when missing everywhere.
    rc=0
    got=$(find_bin mp-hotspot-nonexistent-bin-xyz 2>/dev/null) || rc=$?
    [ "$rc" -ne 0 ] || fail "expected find_bin for nonexistent binary to fail, got '$got'"
    printf 'Sub-check 4d ok: missing binary returned non-zero (rc=%s)\n' "$rc"
}

# ------------------------------------------------------------------------------
# Test 5: cancel exits 130 cleanly for join-up and host-up
# ------------------------------------------------------------------------------
test_cancel_exits_130() {
    # --- Sub-check 5a: join-up cancel via sentinel file ---
    setup_case "test5a_join_cancel_file"
    printf 'SCANNING\n' > "$CASE_DIR/wpa_cli_state"
    printf '\n' > "$CASE_DIR/wpa_cli_freq"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"

    stdout_file="$CASE_DIR/join.out"
    stderr_file="$CASE_DIR/join.err"

    sh "$PATCHED_RUN" join-up 15 >"$stdout_file" 2>"$stderr_file" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && [ -f "$MOCK_RUN/wpa.pid" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done

    if [ ! -f "$MOCK_RUN/op.pid" ] || [ ! -f "$MOCK_RUN/wpa.pid" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "join-up did not reach polling loop (stderr: $(cat "$stderr_file" 2>/dev/null || true))"
    fi

    wpa_pid=$(cat "$MOCK_RUN/wpa.pid" 2>/dev/null || true)
    : > "$MOCK_RUN/cancel"

    rc=0
    wait "$op_pid" || rc=$?
    [ "$rc" -eq 130 ] || fail "join-up (cancel file) expected rc=130, got rc=$rc (stderr: $(cat "$stderr_file"))"
    grep -q 'mp-hotspot: cancelled' "$stderr_file" \
        || fail "expected 'mp-hotspot: cancelled' on stderr, got: $(cat "$stderr_file")"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN to be cleaned up on join-up cancel"
    if [ -n "$wpa_pid" ] && kill -0 "$wpa_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected wpa_supplicant daemon ($wpa_pid) to be stopped on cancel"
    fi
    kill_case_daemons
    printf 'Sub-check 5a ok: join-up cancelled via sentinel file -> rc=130, stderr ok, state dir & daemon cleaned up\n'

    # --- Sub-check 5b: join-up cancel via `mp-hotspot cancel` CLI ---
    setup_case "test5b_join_cancel_cli"
    printf 'SCANNING\n' > "$CASE_DIR/wpa_cli_state"
    printf '\n' > "$CASE_DIR/wpa_cli_freq"
    printf '0.1\n' > "$CASE_DIR/real_sleep_sec"

    stdout_file="$CASE_DIR/join.out"
    stderr_file="$CASE_DIR/join.err"

    sh "$PATCHED_RUN" join-up 15 >"$stdout_file" 2>"$stderr_file" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && [ -f "$MOCK_RUN/wpa.pid" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done

    if [ ! -f "$MOCK_RUN/op.pid" ] || [ ! -f "$MOCK_RUN/wpa.pid" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "join-up (CLI cancel) did not reach polling loop (stderr: $(cat "$stderr_file" 2>/dev/null || true))"
    fi

    wpa_pid=$(cat "$MOCK_RUN/wpa.pid" 2>/dev/null || true)
    cancel_rc=0
    sh "$PATCHED_RUN" cancel || cancel_rc=$?
    [ "$cancel_rc" -eq 0 ] || fail "mp-hotspot cancel CLI returned rc=$cancel_rc"

    rc=0
    wait "$op_pid" || rc=$?
    [ "$rc" -eq 130 ] || fail "join-up (cancel CLI) expected rc=130, got rc=$rc (stderr: $(cat "$stderr_file"))"
    grep -q 'mp-hotspot: cancelled' "$stderr_file" \
        || fail "expected 'mp-hotspot: cancelled' on stderr (CLI cancel), got: $(cat "$stderr_file")"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN to be cleaned up on cancel CLI"
    if [ -n "$wpa_pid" ] && kill -0 "$wpa_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected wpa_supplicant daemon ($wpa_pid) to be stopped on cancel CLI"
    fi
    kill_case_daemons
    printf 'Sub-check 5b ok: join-up cancelled via mp-hotspot cancel CLI -> rc=130, stderr ok, cleaned up\n'

    # --- Sub-check 5c: host-up cancel while waiting for AP-ENABLED ---
    setup_case "test5c_host_cancel"
    printf 'hang\n' > "$CASE_DIR/hostapd_mode"
    printf '0.15\n' > "$CASE_DIR/real_sleep_sec"

    stdout_file="$CASE_DIR/host.out"
    stderr_file="$CASE_DIR/host.err"

    sh "$PATCHED_RUN" host-up >"$stdout_file" 2>"$stderr_file" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && [ -f "$MOCK_RUN/hostapd.pid" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done

    if [ ! -f "$MOCK_RUN/op.pid" ] || [ ! -f "$MOCK_RUN/hostapd.pid" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "host-up did not reach AP-ENABLED wait loop (stderr: $(cat "$stderr_file" 2>/dev/null || true))"
    fi

    hostapd_pid=$(cat "$MOCK_RUN/hostapd.pid" 2>/dev/null || true)
    : > "$MOCK_RUN/cancel"

    rc=0
    wait "$op_pid" || rc=$?
    [ "$rc" -eq 130 ] || fail "host-up cancel expected rc=130, got rc=$rc (stderr: $(cat "$stderr_file"))"
    grep -q 'mp-hotspot: cancelled' "$stderr_file" \
        || fail "expected 'mp-hotspot: cancelled' on stderr (host-up cancel), got: $(cat "$stderr_file")"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN to be cleaned up on host-up cancel"
    if [ -n "$hostapd_pid" ] && kill -0 "$hostapd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected hostapd daemon ($hostapd_pid) to be stopped on host-up cancel"
    fi
    kill_case_daemons
    printf 'Sub-check 5c ok: host-up cancelled while waiting for AP-ENABLED -> rc=130, stderr ok, cleaned up\n'
}

wait_for_line() {
    wf_file=$1
    wf_line=$2
    wf_tries=${3:-20}
    wf_i=0
    while [ "$wf_i" -lt "$wf_tries" ]; do
        grep -Fxq "$wf_line" "$wf_file" 2>/dev/null && return 0
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        wf_i=$((wf_i + 1))
    done
    return 1
}

# ------------------------------------------------------------------------------
# Test 6: down restores managed mode + home Wi-Fi (idempotent)
# ------------------------------------------------------------------------------
test_down_restores_managed_and_wifi() {
    setup_case "test6_down_restore"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    rc=0
    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host-up.out" 2>"$CASE_DIR/host-up.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "host-up failed with rc=$rc (stderr: $(cat "$CASE_DIR/host-up.err"))"
    assert_file_has_line "$MOCK_RUN/state" "was_wifi=1"

    hostapd_pid=$(cat "$MOCK_RUN/hostapd.pid" 2>/dev/null || true)
    udhcpd_pid=$(cat "$MOCK_RUN/udhcpd.pid" 2>/dev/null || true)
    [ -n "$hostapd_pid" ] && kill -0 "$hostapd_pid" 2>/dev/null || fail "hostapd not running after host-up"
    [ -n "$udhcpd_pid" ] && kill -0 "$udhcpd_pid" 2>/dev/null || fail "udhcpd not running after host-up"

    : > "$MOCK_LOGS/ip.log"
    : > "$MOCK_LOGS/iw.log"
    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/wifi.log"

    rc=0
    sh "$PATCHED_RUN" down >"$CASE_DIR/down.out" 2>"$CASE_DIR/down.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "down failed with rc=$rc (stderr: $(cat "$CASE_DIR/down.err"))"

    if kill -0 "$hostapd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected hostapd ($hostapd_pid) to be stopped on down"
    fi
    if kill -0 "$udhcpd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected udhcpd ($udhcpd_pid) to be stopped on down"
    fi
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed on down"

    down_line=$(grep -n '^ip link set wlan0 down$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    managed_line=$(grep -n '^iw dev wlan0 set type managed$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    up_line=$(grep -n '^ip link set wlan0 up$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip addr flush dev wlan0"
    [ -n "$down_line" ] || fail "expected 'ip link set wlan0 down' in events.log (got: $(cat "$MOCK_LOGS/events.log"))"
    [ -n "$managed_line" ] || fail "expected 'iw dev wlan0 set type managed' in events.log (got: $(cat "$MOCK_LOGS/events.log"))"
    [ -n "$up_line" ] || fail "expected 'ip link set wlan0 up' in events.log (got: $(cat "$MOCK_LOGS/events.log"))"
    [ "$down_line" -lt "$managed_line" ] || fail "expected 'ip link set wlan0 down' ($down_line) before 'iw dev wlan0 set type managed' ($managed_line)"
    [ "$managed_line" -lt "$up_line" ] || fail "expected 'iw dev wlan0 set type managed' ($managed_line) before 'ip link set wlan0 up' ($up_line)"

    wait_for_line "$MOCK_LOGS/wifi.log" "wifi up" 20 \
        || fail "expected 'wifi up' in $MOCK_LOGS/wifi.log (got: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || echo '<missing>'))"
    "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1

    grep -q "enter cmd='down'" "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected entry log for down in $MOCK_LOG_DIR/mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    printf 'Sub-check 6a ok: down stopped daemons, reset wlan0 to managed in order, restored wifi up, and logged entry\n'

    # Sub-check 6b: idempotency + MP_HOTSPOT_NO_RESTORE=1
    : > "$MOCK_LOGS/wifi.log"
    : > "$MOCK_LOGS/iw.log"
    : > "$MOCK_LOGS/ip.log"

    rc=0
    MP_HOTSPOT_NO_RESTORE=1 sh "$PATCHED_RUN" down >"$CASE_DIR/down2.out" 2>"$CASE_DIR/down2.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "second down failed with rc=$rc (stderr: $(cat "$CASE_DIR/down2.err"))"
    "$REAL_SLEEP" 0.1 2>/dev/null || "$REAL_SLEEP" 1

    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set type managed"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip link set wlan0 up"
    assert_file_lacks_pattern "$MOCK_LOGS/wifi.log" '^wifi up$'
    printf 'Sub-check 6b ok: idempotent down with MP_HOTSPOT_NO_RESTORE=1 reset managed mode without calling wifi up\n'

    kill_case_daemons
}

# ------------------------------------------------------------------------------
# Test 7: failure and cancel traps auto-restore home Wi-Fi and managed mode
# ------------------------------------------------------------------------------
test_failure_and_cancel_restore_wifi() {
    # --- Sub-check 7a: host-up failure on both 5 GHz and 2.4 GHz ---
    setup_case "test7a_host_fail_all"
    printf 'fail_all\n' > "$CASE_DIR/hostapd_mode"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    rc=0
    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host.out" 2>"$CASE_DIR/host.err" || rc=$?
    [ "$rc" -eq 4 ] || fail "host-up fail_all expected rc=4, got rc=$rc (stderr: $(cat "$CASE_DIR/host.err"))"

    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set type managed"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip link set wlan0 up"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed on host-up failure"
    wait_for_line "$MOCK_LOGS/wifi.log" "wifi up" 20 \
        || fail "expected 'wifi up' restored on host-up failure (got: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || echo '<missing>'))"
    grep -q "enter cmd='host-up'" "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected entry log for host-up in mp-hotspot.log"
    grep -q 'ERROR (rc=4)' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected ERROR (rc=4) in mp-hotspot.log"
    kill_case_daemons
    printf 'Sub-check 7a ok: host-up fail_all -> rc=4, managed mode + wifi up restored, entry + ERROR logged\n'

    # --- Sub-check 7b: SIGTERM trap mid-host-up ---
    setup_case "test7b_host_sigterm"
    printf 'hang\n' > "$CASE_DIR/hostapd_mode"
    printf '0.1\n' > "$CASE_DIR/real_sleep_sec"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host.out" 2>"$CASE_DIR/host.err" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && [ -f "$MOCK_RUN/hostapd.pid" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done
    if [ ! -f "$MOCK_RUN/op.pid" ] || [ ! -f "$MOCK_RUN/hostapd.pid" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "host-up did not start hostapd before SIGTERM (stderr: $(cat "$CASE_DIR/host.err" 2>/dev/null || true))"
    fi

    hostapd_pid=$(cat "$MOCK_RUN/hostapd.pid" 2>/dev/null || true)
    kill -TERM "$op_pid" 2>/dev/null || :

    rc=0
    wait "$op_pid" || rc=$?
    [ "$rc" -eq 143 ] || fail "host-up SIGTERM expected rc=143, got rc=$rc (stderr: $(cat "$CASE_DIR/host.err"))"

    if [ -n "$hostapd_pid" ] && kill -0 "$hostapd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected hostapd ($hostapd_pid) killed by SIGTERM trap"
    fi
    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set type managed"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip link set wlan0 up"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed by SIGTERM trap"
    wait_for_line "$MOCK_LOGS/wifi.log" "wifi up" 20 \
        || fail "expected 'wifi up' restored by SIGTERM trap (got: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || echo '<missing>'))"
    grep -qi 'trap' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected trap cleanup logged in mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    kill_case_daemons
    printf 'Sub-check 7b ok: host-up SIGTERM trap -> rc=143, hostapd killed, managed mode + wifi up restored, trap logged\n'

    # --- Sub-check 7c: join-up cancel auto-restores home Wi-Fi ---
    setup_case "test7c_join_cancel_restore"
    printf 'SCANNING\n' > "$CASE_DIR/wpa_cli_state"
    printf '\n' > "$CASE_DIR/wpa_cli_freq"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    sh "$PATCHED_RUN" join-up 15 >"$CASE_DIR/join.out" 2>"$CASE_DIR/join.err" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/wpa.pid" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done
    if [ ! -f "$MOCK_RUN/wpa.pid" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "join-up did not write wpa.pid before cancel (stderr: $(cat "$CASE_DIR/join.err" 2>/dev/null || true))"
    fi

    : > "$MOCK_RUN/cancel"
    rc=0
    wait "$op_pid" || rc=$?
    [ "$rc" -eq 130 ] || fail "join-up cancel expected rc=130, got rc=$rc (stderr: $(cat "$CASE_DIR/join.err"))"

    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set type managed"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip link set wlan0 up"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed on join-up cancel"
    wait_for_line "$MOCK_LOGS/wifi.log" "wifi up" 20 \
        || fail "expected 'wifi up' restored on join-up cancel (got: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || echo '<missing>'))"
    kill_case_daemons
    printf 'Sub-check 7c ok: join-up cancel -> rc=130, managed mode + wifi up restored\n'

    # --- Sub-check 7d: cancel with MP_HOTSPOT_NO_RESTORE=1 falling back to SIGTERM ---
    setup_case "test7d_cancel_sigterm_no_restore"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"
    : > "$CASE_DIR/block_wifi_down"

    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host.out" 2>"$CASE_DIR/host.err" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && grep -Fxq 'wifi down' "$MOCK_LOGS/wifi.log" 2>/dev/null; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done
    if [ ! -f "$MOCK_RUN/op.pid" ] || ! grep -Fxq 'wifi down' "$MOCK_LOGS/wifi.log" 2>/dev/null; then
        : > "$CASE_DIR/release_wifi_down"
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "host-up did not block in wifi down (wifi.log: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || true))"
    fi

    : > "$MOCK_LOGS/sleep.log"
    MP_HOTSPOT_NO_RESTORE=1 sh "$PATCHED_RUN" cancel >"$CASE_DIR/cancel.out" 2>"$CASE_DIR/cancel.err" &
    cancel_pid=$!

    # Wait until cancel completes its 12-iteration cooperative wait and enters post-SIGTERM polling (>=13 sleeps).
    waited=0
    while [ "$waited" -lt 200 ]; do
        sc=$(wc -l < "$MOCK_LOGS/sleep.log" 2>/dev/null | tr -cd '0-9')
        [ -n "$sc" ] || sc=0
        if [ "$sc" -ge 13 ]; then
            break
        fi
        kill -0 "$cancel_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done
    sc=$(wc -l < "$MOCK_LOGS/sleep.log" 2>/dev/null | tr -cd '0-9')
    [ -n "$sc" ] || sc=0
    if [ "$sc" -lt 13 ]; then
        : > "$CASE_DIR/release_wifi_down"
        wait "$cancel_pid" 2>/dev/null || :
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "cancel did not reach post-SIGTERM wait loop (sleep count=$sc)"
    fi

    : > "$CASE_DIR/release_wifi_down"
    cancel_rc=0
    wait "$cancel_pid" || cancel_rc=$?
    op_rc=0
    wait "$op_pid" || op_rc=$?
    [ "$cancel_rc" -eq 0 ] || fail "cancel expected rc=0, got rc=$cancel_rc (stderr: $(cat "$CASE_DIR/cancel.err"))"
    [ "$op_rc" -eq 143 ] || fail "host-up expected rc=143 after SIGTERM fallback, got rc=$op_rc (stderr: $(cat "$CASE_DIR/host.err"))"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed after cancel SIGTERM fallback"
    grep -q 'trap TERM cleanup (rc=143)' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected 'trap TERM cleanup (rc=143)' in mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    td_cnt=$(grep -c 'mp-hotspot: tearing down' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || true)
    [ "$td_cnt" -eq 1 ] || fail "expected exactly 1 teardown (no concurrent do_down), got $td_cnt (log: $(cat "$MOCK_LOG_DIR/mp-hotspot.log"))"
    assert_file_lacks_pattern "$MOCK_LOGS/wifi.log" '^wifi up$'
    kill_case_daemons
    printf 'Sub-check 7d ok: cancel NO_RESTORE SIGTERM fallback -> op rc=143, cancel rc=0, single teardown, no wifi up\n'
}

# ------------------------------------------------------------------------------
# Test 8: join-up logs entry and failure paths to mp-hotspot.log
# ------------------------------------------------------------------------------
test_join_up_logs_entry_and_failures() {
    # --- Sub-check 8a: wpa_supplicant fails -> rc=4 ---
    setup_case "test8a_join_wpa_fail"
    printf 'fail\n' > "$CASE_DIR/wpa_mode"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    rc=0
    sh "$PATCHED_RUN" join-up 5 >"$CASE_DIR/join.out" 2>"$CASE_DIR/join.err" || rc=$?
    [ "$rc" -eq 4 ] || fail "join-up wpa_supplicant fail expected rc=4, got rc=$rc (stderr: $(cat "$CASE_DIR/join.err"))"

    grep -q "enter cmd='join-up 5'" "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected entry log 'join-up 5' in mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    grep -q 'ERROR (rc=4)' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected ERROR (rc=4) in mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set type managed"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip link set wlan0 up"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed on join-up wpa_supplicant failure"
    wait_for_line "$MOCK_LOGS/wifi.log" "wifi up" 20 \
        || fail "expected 'wifi up' restored on join-up wpa_supplicant failure"
    kill_case_daemons
    printf 'Sub-check 8a ok: join-up wpa_supplicant failure -> rc=4, entry + ERROR logged, managed + wifi up restored\n'

    # --- Sub-check 8b: wpa_cli SCANNING timeout -> rc=5 ---
    setup_case "test8b_join_timeout"
    printf 'SCANNING\n' > "$CASE_DIR/wpa_cli_state"
    printf '\n' > "$CASE_DIR/wpa_cli_freq"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    rc=0
    sh "$PATCHED_RUN" join-up 1 >"$CASE_DIR/join.out" 2>"$CASE_DIR/join.err" || rc=$?
    [ "$rc" -eq 5 ] || fail "join-up timeout expected rc=5, got rc=$rc (stderr: $(cat "$CASE_DIR/join.err"))"

    grep -q "enter cmd='join-up 1'" "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected entry log 'join-up 1' in mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    grep -q 'ERROR (rc=5)' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected ERROR (rc=5) in mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set type managed"
    assert_file_has_line "$MOCK_LOGS/ip.log" "ip link set wlan0 up"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed on join-up timeout"
    wait_for_line "$MOCK_LOGS/wifi.log" "wifi up" 20 \
        || fail "expected 'wifi up' restored on join-up timeout"
    kill_case_daemons
    printf 'Sub-check 8b ok: join-up timeout -> rc=5, entry + ERROR logged, managed + wifi up restored\n'
}

# ------------------------------------------------------------------------------
# Test 9: wifi stops active hotspot before launching wpa_supplicant
# ------------------------------------------------------------------------------
test_wifi_stops_active_hotspot() {
    # --- Sub-check 9a: active AP hotspot cleared by wifi up ---
    setup_case "test9a_wifi_clears_host_ap"
    rc=0
    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host.out" 2>"$CASE_DIR/host.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "host-up failed with rc=$rc (stderr: $(cat "$CASE_DIR/host.err"))"

    hostapd_pid=$(cat "$MOCK_RUN/hostapd.pid" 2>/dev/null || true)
    udhcpd_pid=$(cat "$MOCK_RUN/udhcpd.pid" 2>/dev/null || true)
    [ -n "$hostapd_pid" ] && kill -0 "$hostapd_pid" 2>/dev/null || fail "hostapd not running before wifi up"
    [ -n "$udhcpd_pid" ] && kill -0 "$udhcpd_pid" 2>/dev/null || fail "udhcpd not running before wifi up"

    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/iw.log"
    : > "$MOCK_LOGS/wpa_supplicant.log"
    : > "$MOCK_LOGS/wifi.log"
    : > "$CASE_DIR/wpa_guard_no_ap"

    rc=0
    sh "$PATCHED_WIFI" up >"$CASE_DIR/wifi.out" 2>"$CASE_DIR/wifi.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "wifi up failed with rc=$rc (stderr: $(cat "$CASE_DIR/wifi.err"))"

    if kill -0 "$hostapd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected hostapd ($hostapd_pid) dead after wifi up"
    fi
    if kill -0 "$udhcpd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected udhcpd ($udhcpd_pid) dead after wifi up"
    fi
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed by wifi up"

    iw_line=$(grep -n '^iw dev wlan0 set type managed$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    wpa_line=$(grep -n '^wpa_supplicant ' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    [ -n "$iw_line" ] && [ -n "$wpa_line" ] && [ "$iw_line" -lt "$wpa_line" ] \
        || fail "expected 'iw dev wlan0 set type managed' before 'wpa_supplicant' (events: $(cat "$MOCK_LOGS/events.log"))"
    grep -Fq -- "-c $MOCK_RUN_BASE/wpa.conf" "$MOCK_LOGS/wpa_supplicant.log" \
        || fail "expected normal wpa_supplicant started with $MOCK_RUN_BASE/wpa.conf (got: $(cat "$MOCK_LOGS/wpa_supplicant.log"))"
    assert_file_lacks_pattern "$MOCK_LOGS/wifi.log" '^wifi up$'
    kill_case_daemons
    printf 'Sub-check 9a ok: wifi up stopped AP hotspot, reset managed before wpa_supplicant, started normal wifi without recursion\n'

    # --- Sub-check 9b: stray hostapd with no $MOCK_RUN directory ---
    setup_case "test9b_wifi_clears_stray_hostapd"
    "$REAL_SLEEP" 300 </dev/null >/dev/null 2>&1 &
    stray_pid=$!
    printf '%s\n' "$stray_pid" > "$CASE_DIR/stray_hostapd.pid"
    printf '%s\n' "$stray_pid" >> "$CASE_DIR/daemon.pids"
    printf '%s\n' "$stray_pid" >> "$ALL_DAEMON_PIDS"
    [ ! -d "$MOCK_RUN" ] || fail "precondition: $MOCK_RUN should not exist"

    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/iw.log"
    : > "$MOCK_LOGS/wpa_supplicant.log"
    : > "$CASE_DIR/wpa_guard_no_ap"

    rc=0
    sh "$PATCHED_WIFI" up >"$CASE_DIR/wifi.out" 2>"$CASE_DIR/wifi.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "wifi up (stray hostapd) failed with rc=$rc (stderr: $(cat "$CASE_DIR/wifi.err"))"

    if kill -0 "$stray_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected stray hostapd ($stray_pid) killed by wifi up"
    fi
    iw_line=$(grep -n '^iw dev wlan0 set type managed$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    wpa_line=$(grep -n '^wpa_supplicant ' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    [ -n "$iw_line" ] && [ -n "$wpa_line" ] && [ "$iw_line" -lt "$wpa_line" ] \
        || fail "expected 'iw dev wlan0 set type managed' before 'wpa_supplicant' for stray hostapd (events: $(cat "$MOCK_LOGS/events.log"))"
    grep -Fq -- "-c $MOCK_RUN_BASE/wpa.conf" "$MOCK_LOGS/wpa_supplicant.log" \
        || fail "expected normal wpa_supplicant started with $MOCK_RUN_BASE/wpa.conf (got: $(cat "$MOCK_LOGS/wpa_supplicant.log"))"
    kill_case_daemons
    printf 'Sub-check 9b ok: wifi up killed stray hostapd, reset managed before wpa_supplicant, started normal wifi\n'

    # --- Sub-check 9c: active join hotspot wpa_supplicant replaced by normal wifi ---
    setup_case "test9c_wifi_clears_join_wpa"
    printf 'COMPLETED\n' > "$CASE_DIR/wpa_cli_state"
    printf '5745\n' > "$CASE_DIR/wpa_cli_freq"
    printf '10.42.0.23\n' > "$CASE_DIR/udhcpc_ip"

    rc=0
    sh "$PATCHED_RUN" join-up 10 >"$CASE_DIR/join.out" 2>"$CASE_DIR/join.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "join-up 10 failed with rc=$rc (stderr: $(cat "$CASE_DIR/join.err"))"

    join_wpa_pid=$(cat "$MOCK_RUN/wpa.pid" 2>/dev/null || true)
    [ -n "$join_wpa_pid" ] && kill -0 "$join_wpa_pid" 2>/dev/null || fail "hotspot wpa_supplicant not running before wifi up"

    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/iw.log"
    : > "$MOCK_LOGS/wpa_supplicant.log"
    : > "$MOCK_LOGS/wifi.log"
    : > "$CASE_DIR/wpa_guard_no_ap"

    rc=0
    sh "$PATCHED_WIFI" up >"$CASE_DIR/wifi.out" 2>"$CASE_DIR/wifi.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "wifi up (active join) failed with rc=$rc (stderr: $(cat "$CASE_DIR/wifi.err"))"

    [ ! -d "$MOCK_RUN" ] || fail "expected hotspot $MOCK_RUN removed by wifi up"
    if kill -0 "$join_wpa_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected hotspot wpa_supplicant ($join_wpa_pid) stopped by wifi up"
    fi
    grep -Fq -- "-c $MOCK_RUN_BASE/wpa.conf" "$MOCK_LOGS/wpa_supplicant.log" \
        || fail "expected normal wpa_supplicant started with $MOCK_RUN_BASE/wpa.conf (got: $(cat "$MOCK_LOGS/wpa_supplicant.log"))"
    assert_file_lacks_pattern "$MOCK_LOGS/wifi.log" '^wifi up$'
    kill_case_daemons
    printf 'Sub-check 9c ok: wifi up cleaned up join hotspot, stopped join wpa_supplicant, started normal wifi\n'

    # --- Sub-check 9d: wifi up while host-up is in flight (WAS_WIFI=1) stops op.pid with no second wifi up ---
    setup_case "test9d_wifi_stops_inflight_host_up"
    printf 'hang\n' > "$CASE_DIR/hostapd_mode"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host.out" 2>"$CASE_DIR/host.err" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && [ -f "$MOCK_RUN/hostapd.pid" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done
    if [ ! -f "$MOCK_RUN/op.pid" ] || [ ! -f "$MOCK_RUN/hostapd.pid" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "host-up did not start hostapd before wifi up (stderr: $(cat "$CASE_DIR/host.err" 2>/dev/null || true))"
    fi

    hostapd_pid=$(cat "$MOCK_RUN/hostapd.pid" 2>/dev/null || true)
    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/iw.log"
    : > "$MOCK_LOGS/wpa_supplicant.log"
    : > "$MOCK_LOGS/wifi.log"
    : > "$CASE_DIR/wpa_guard_no_ap"

    rc=0
    sh "$PATCHED_WIFI" up >"$CASE_DIR/wifi.out" 2>"$CASE_DIR/wifi.err" || rc=$?
    op_rc=0
    wait "$op_pid" || op_rc=$?
    [ "$rc" -eq 0 ] || fail "wifi up (in-flight host-up) failed with rc=$rc (stderr: $(cat "$CASE_DIR/wifi.err"))"
    [ "$op_rc" -ne 0 ] || fail "expected in-flight host-up to abort non-zero, got rc=0"
    if [ -n "$hostapd_pid" ] && kill -0 "$hostapd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected in-flight hostapd ($hostapd_pid) dead after wifi up"
    fi
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed after wifi up stopped in-flight host-up"
    iw_line=$(grep -n '^iw dev wlan0 set type managed$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    wpa_line=$(grep -n '^wpa_supplicant ' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    [ -n "$iw_line" ] && [ -n "$wpa_line" ] && [ "$iw_line" -lt "$wpa_line" ] \
        || fail "expected 'iw dev wlan0 set type managed' before 'wpa_supplicant' (events: $(cat "$MOCK_LOGS/events.log"))"
    wpa_cnt=$(grep -c '^wpa_supplicant ' "$MOCK_LOGS/wpa_supplicant.log" 2>/dev/null || true)
    [ "$wpa_cnt" -eq 1 ] || fail "expected exactly 1 wpa_supplicant launch, got $wpa_cnt (log: $(cat "$MOCK_LOGS/wpa_supplicant.log"))"
    grep -Fq -- "-c $MOCK_RUN_BASE/wpa.conf" "$MOCK_LOGS/wpa_supplicant.log" \
        || fail "expected normal wpa_supplicant started with $MOCK_RUN_BASE/wpa.conf (got: $(cat "$MOCK_LOGS/wpa_supplicant.log"))"
    td_cnt=$(grep -c 'mp-hotspot: tearing down' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || true)
    [ "$td_cnt" -eq 1 ] || fail "expected exactly 1 teardown when wifi up stops in-flight host-up, got $td_cnt (log: $(cat "$MOCK_LOG_DIR/mp-hotspot.log"))"
    assert_file_lacks_pattern "$MOCK_LOGS/wifi.log" '^wifi up$'
    kill_case_daemons
    printf 'Sub-check 9d ok: wifi up stopped in-flight host-up (rc=%s), single teardown, no second wifi up, normal wpa_supplicant started\n' "$op_rc"

    # --- Sub-check 9e: wifi does NOT hold wifi.lock while calling mp-hotspot down ---
    setup_case "test9e_wifi_no_lock_during_mp_hotspot"
    SPY_MP="$CASE_DIR/mp-hotspot-spy"
    cat > "$SPY_MP" <<EOF
#!/bin/sh
if [ -f "$CASE_DIR/wifi_lock_held" ]; then
    lock_state=HELD
else
    lock_state=FREE
fi
printf '%s lock=%s\n' "\$*" "\$lock_state" >> "$MOCK_LOGS/mp_lock_check.log"
printf 'mp-hotspot-spy %s lock=%s\n' "\$*" "\$lock_state" >> "$MOCK_LOGS/events.log"
exec "$PATCHED_RUN" "\$@"
EOF
    chmod +x "$SPY_MP"

    tr -d '\r' < "$WIFI_SRC" | sed \
        -e "s|/usr/libexec/banana/mp-hotspot|$SPY_MP|g" \
        -e "s|/usr/libexec/banana/wifi|$PATCHED_WIFI|g" \
        -e "s|/run/banana|$MOCK_RUN_BASE|g" \
        -e "s|/run/wpa_supplicant|$MOCK_CTRL|g" \
        -e "s|/data/banana/wifi.conf|$MOCK_DATA/wifi.conf|g" \
        -e "s|/data/banana/logs/sleep.log|$MOCK_LOG_DIR/sleep.log|g" \
        -e "s|/sys/|$MOCK_SYS/|g" \
        > "$PATCHED_WIFI"
    chmod +x "$PATCHED_WIFI"

    # 9e(i): wifi up pre-lock clear_hotspot path
    rc=0
    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host.out" 2>"$CASE_DIR/host.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "host-up (9e-i) failed with rc=$rc (stderr: $(cat "$CASE_DIR/host.err"))"
    hostapd_pid=$(cat "$MOCK_RUN/hostapd.pid" 2>/dev/null || true)

    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/flock.log"
    : > "$MOCK_LOGS/mp_lock_check.log"
    rm -f "$CASE_DIR/wifi_lock_held"

    rc=0
    sh "$PATCHED_WIFI" up >"$CASE_DIR/wifi.out" 2>"$CASE_DIR/wifi.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "wifi up (9e-i) failed with rc=$rc (stderr: $(cat "$CASE_DIR/wifi.err"))"
    assert_file_has_line "$MOCK_LOGS/mp_lock_check.log" "down lock=FREE"
    assert_file_lacks_pattern "$MOCK_LOGS/mp_lock_check.log" "lock=HELD"
    spy_line=$(grep -n '^mp-hotspot-spy down lock=FREE$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    lock_line=$(grep -n '^flock 9$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    [ -n "$spy_line" ] && [ -n "$lock_line" ] && [ "$spy_line" -lt "$lock_line" ] \
        || fail "expected mp-hotspot down before flock 9 in wifi up (events: $(cat "$MOCK_LOGS/events.log"))"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed in 9e(i)"
    if [ -n "$hostapd_pid" ] && kill -0 "$hostapd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected hostapd ($hostapd_pid) dead in 9e(i)"
    fi
    kill_case_daemons

    # 9e(ii): hotspot starts between pre-lock clear_hotspot and flock 9 -> up() drops lock 9 before clear_hotspot
    rm -rf "$MOCK_RUN" "$CASE_DIR/wifi_lock_held"
    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/flock.log"
    : > "$MOCK_LOGS/mp_lock_check.log"
    : > "$CASE_DIR/spawn_hotspot_on_lock9"

    rc=0
    sh "$PATCHED_WIFI" up >"$CASE_DIR/wifi2.out" 2>"$CASE_DIR/wifi2.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "wifi up (9e-ii) failed with rc=$rc (stderr: $(cat "$CASE_DIR/wifi2.err"))"
    assert_file_has_line "$MOCK_LOGS/mp_lock_check.log" "down lock=FREE"
    assert_file_lacks_pattern "$MOCK_LOGS/mp_lock_check.log" "lock=HELD"
    first_lock=$(grep -n '^flock 9$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    unlock_line=$(grep -n '^flock -u 9$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    spy_line=$(grep -n '^mp-hotspot-spy down lock=FREE$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    relock_line=$(grep -n '^flock 9$' "$MOCK_LOGS/events.log" | sed -n '2p' | cut -d: -f1)
    [ -n "$first_lock" ] && [ -n "$unlock_line" ] && [ -n "$spy_line" ] && [ -n "$relock_line" ] \
        && [ "$first_lock" -lt "$unlock_line" ] && [ "$unlock_line" -lt "$spy_line" ] && [ "$spy_line" -lt "$relock_line" ] \
        || fail "expected flock 9 -> flock -u 9 -> mp-hotspot down (FREE) -> flock 9 (events: $(cat "$MOCK_LOGS/events.log"))"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed in 9e(ii)"
    kill_case_daemons

    # 9e(iii): wifi scan pre-lock clear_hotspot path
    rm -rf "$MOCK_RUN" "$CASE_DIR/wifi_lock_held"
    rc=0
    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host3.out" 2>"$CASE_DIR/host3.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "host-up (9e-iii) failed with rc=$rc (stderr: $(cat "$CASE_DIR/host3.err"))"

    : > "$MOCK_LOGS/events.log"
    : > "$MOCK_LOGS/flock.log"
    : > "$MOCK_LOGS/mp_lock_check.log"
    rm -f "$CASE_DIR/wifi_lock_held"

    rc=0
    sh "$PATCHED_WIFI" scan >"$CASE_DIR/scan.out" 2>"$CASE_DIR/scan.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "wifi scan (9e-iii) failed with rc=$rc (stderr: $(cat "$CASE_DIR/scan.err"))"
    assert_file_has_line "$MOCK_LOGS/mp_lock_check.log" "down lock=FREE"
    assert_file_lacks_pattern "$MOCK_LOGS/mp_lock_check.log" "lock=HELD"
    spy_line=$(grep -n '^mp-hotspot-spy down lock=FREE$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    lock_line=$(grep -n '^flock 9$' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    [ -n "$spy_line" ] && [ -n "$lock_line" ] && [ "$spy_line" -lt "$lock_line" ] \
        || fail "expected mp-hotspot down before flock 9 in wifi scan (events: $(cat "$MOCK_LOGS/events.log"))"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed in 9e(iii)"
    kill_case_daemons
    printf 'Sub-check 9e ok: wifi up, up() race fallback, and wifi scan never hold wifi.lock while calling mp-hotspot down\n'
}

# ------------------------------------------------------------------------------
# Test 10: sleep.d/10-wifi pre handles in-flight host-up (was_wifi) and stray hostapd
# ------------------------------------------------------------------------------
test_sleep_hook_pre_hotspot() {
    # --- Sub-check 10a: in-flight host-up (was_wifi=1, state absent, wpa.pid deleted) ---
    setup_case "test10a_sleep_pre_inflight_host_up"
    mkdir -p "$MOCK_SYS/module/rtw88_8821cs"
    printf 'hang\n' > "$CASE_DIR/hostapd_mode"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"

    sh "$PATCHED_RUN" host-up >"$CASE_DIR/host.out" 2>"$CASE_DIR/host.err" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && [ -f "$MOCK_RUN/hostapd.pid" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done
    if [ ! -f "$MOCK_RUN/op.pid" ] || [ ! -f "$MOCK_RUN/hostapd.pid" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "host-up did not reach AP-ENABLED wait before 10-wifi pre (stderr: $(cat "$CASE_DIR/host.err" 2>/dev/null || true))"
    fi

    hostapd_pid=$(cat "$MOCK_RUN/hostapd.pid" 2>/dev/null || true)
    assert_file_has_line "$MOCK_RUN/was_wifi" "1"
    [ ! -f "$MOCK_RUN/state" ] || fail "precondition: $MOCK_RUN/state should not exist during in-flight host-up"
    [ ! -f "$MOCK_RUN_BASE/wpa.pid" ] || fail "precondition: $MOCK_RUN_BASE/wpa.pid should already be deleted by wifi down"

    : > "$MOCK_LOGS/wifi.log"
    : > "$MOCK_LOGS/modprobe.log"

    rc=0
    sh "$PATCHED_SLEEP_WIFI" pre >"$CASE_DIR/sleep.out" 2>"$CASE_DIR/sleep.err" || rc=$?
    op_rc=0
    wait "$op_pid" || op_rc=$?
    [ "$rc" -eq 0 ] || fail "10-wifi pre failed with rc=$rc (stderr: $(cat "$CASE_DIR/sleep.err"))"
    [ "$op_rc" -ne 0 ] || fail "expected in-flight host-up to abort non-zero on 10-wifi pre, got rc=0"
    [ -f "$MOCK_RUN_BASE/wifi-was-up" ] || fail "expected $MOCK_RUN_BASE/wifi-was-up to be touched from mp-hotspot/was_wifi"
    [ -f "$MOCK_RUN_BASE/wifi-unloaded" ] || fail "expected $MOCK_RUN_BASE/wifi-unloaded to be touched"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed by 10-wifi pre"
    if [ -n "$hostapd_pid" ] && kill -0 "$hostapd_pid" 2>/dev/null; then
        kill_case_daemons
        fail "expected hostapd ($hostapd_pid) dead after 10-wifi pre"
    fi
    assert_file_has_line "$MOCK_LOGS/wifi.log" "wifi down"
    assert_file_lacks_pattern "$MOCK_LOGS/wifi.log" '^wifi up$'
    assert_file_has_line "$MOCK_LOGS/modprobe.log" "modprobe -r rtw88_8821cs"
    kill_case_daemons
    printf 'Sub-check 10a ok: 10-wifi pre preserved wifi-was-up from was_wifi, cancelled host-up (rc=%s) with no wifi up, removed state dir\n' "$op_rc"

    # --- Sub-check 10b: stray hostapd without $MOCK_RUN dir ---
    setup_case "test10b_sleep_pre_stray_hostapd"
    mkdir -p "$MOCK_SYS/module/rtw88_8821cs"
    SPY_MP="$CASE_DIR/mp-hotspot-spy"
    cat > "$SPY_MP" <<EOF
#!/bin/sh
printf '%s no_restore=%s\n' "\$*" "\${MP_HOTSPOT_NO_RESTORE:-0}" >> "$MOCK_LOGS/mp_sleep_check.log"
exec "$PATCHED_RUN" "\$@"
EOF
    chmod +x "$SPY_MP"
    tr -d '\r' < "$SLEEP_WIFI_SRC" | sed \
        -e "s|/usr/libexec/banana/mp-hotspot|$SPY_MP|g" \
        -e "s|/usr/libexec/banana/wifi|$MOCK_WIFI|g" \
        -e "s|/run/banana|$MOCK_RUN_BASE|g" \
        -e "s|/sys/|$MOCK_SYS/|g" \
        > "$PATCHED_SLEEP_WIFI"
    chmod +x "$PATCHED_SLEEP_WIFI"

    "$REAL_SLEEP" 300 </dev/null >/dev/null 2>&1 &
    stray_pid=$!
    printf '%s\n' "$stray_pid" > "$CASE_DIR/stray_hostapd.pid"
    printf '%s\n' "$stray_pid" >> "$CASE_DIR/daemon.pids"
    printf '%s\n' "$stray_pid" >> "$ALL_DAEMON_PIDS"
    [ ! -d "$MOCK_RUN" ] || fail "precondition: $MOCK_RUN should not exist"
    [ ! -f "$MOCK_RUN_BASE/wpa.pid" ] || fail "precondition: $MOCK_RUN_BASE/wpa.pid should not exist"

    : > "$MOCK_LOGS/wifi.log"
    : > "$MOCK_LOGS/modprobe.log"
    : > "$MOCK_LOGS/mp_sleep_check.log"

    rc=0
    sh "$PATCHED_SLEEP_WIFI" pre >"$CASE_DIR/sleep.out" 2>"$CASE_DIR/sleep.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "10-wifi pre (stray hostapd) failed with rc=$rc (stderr: $(cat "$CASE_DIR/sleep.err"))"
    # Note: mp-hotspot's stop_daemons() kills stray hostapd via /proc/*/cmdline match ("hostapd"),
    # which does not match the mocked `sleep 300` argv[0], so verify the real `mp-hotspot down` call
    # and its no_restore teardown directly.
    assert_file_has_line "$MOCK_LOGS/mp_sleep_check.log" "down no_restore=1"
    assert_file_lacks_pattern "$MOCK_LOGS/mp_sleep_check.log" '^cancel '
    grep -q 'mp-hotspot: tearing down (restore_wifi=0 no_restore=1)' "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected mp-hotspot down teardown log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"
    [ ! -f "$MOCK_RUN_BASE/wifi-was-up" ] || fail "expected wifi-was-up NOT touched for stray hostapd without wpa.pid"
    [ -f "$MOCK_RUN_BASE/wifi-unloaded" ] || fail "expected $MOCK_RUN_BASE/wifi-unloaded to be touched"
    assert_file_has_line "$MOCK_LOGS/wifi.log" "wifi down"
    assert_file_lacks_pattern "$MOCK_LOGS/wifi.log" '^wifi up$'
    assert_file_has_line "$MOCK_LOGS/modprobe.log" "modprobe -r rtw88_8821cs"
    kill_case_daemons
    printf 'Sub-check 10b ok: 10-wifi pre invoked mp-hotspot down (no_restore=1) for stray hostapd without state dir or false wifi-was-up\n'
}

# ------------------------------------------------------------------------------
# Test 11: auto joins immediately when BananaDS-MP is visible on initial scan
# ------------------------------------------------------------------------------
test_auto_joins_immediately() {
    setup_case "test11_auto_join_immediate"
    printf '1\n' > "$CASE_DIR/iw_scan_match_on"
    printf 'COMPLETED\n' > "$CASE_DIR/wpa_cli_state"
    printf '5745\n' > "$CASE_DIR/wpa_cli_freq"
    printf '10.42.0.23\n' > "$CASE_DIR/udhcpc_ip"

    stdout_file="$CASE_DIR/auto.out"
    stderr_file="$CASE_DIR/auto.err"

    rc=0
    sh "$PATCHED_RUN" auto 10 >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "auto 10 failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    out_val=$(tr -d '\r\n' < "$stdout_file")
    [ "$out_val" = "join 10.42.0.1" ] || fail "expected stdout 'join 10.42.0.1', got '$out_val'"
    grep -Fxq 'PROGRESS:Looking for another handheld...' "$stderr_file" \
        || fail "expected 'PROGRESS:Looking for another handheld...' on stderr (got: $(cat "$stderr_file"))"

    [ ! -s "$MOCK_LOGS/hostapd.log" ] || fail "expected hostapd NOT to be invoked (got: $(cat "$MOCK_LOGS/hostapd.log"))"
    wd_cnt=$(grep -c '^wifi down$' "$MOCK_LOGS/wifi.log" 2>/dev/null || true)
    [ "$wd_cnt" -le 1 ] || fail "expected wifi down at most once, got $wd_cnt (log: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || true))"
    [ -s "$MOCK_LOGS/wpa_supplicant.log" ] || fail "expected wpa_supplicant to have run"
    [ -s "$MOCK_LOGS/udhcpc.log" ] || fail "expected udhcpc to have run"

    state="$MOCK_RUN/state"
    [ -r "$state" ] || fail "missing $state"
    assert_file_has_line "$state" "role=join"
    assert_file_has_line "$state" "host_ip=10.42.0.1"

    grep -q "enter cmd='auto 10'" "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null \
        || fail "expected entry log for 'auto 10' in mp-hotspot.log (got: $(cat "$MOCK_LOG_DIR/mp-hotspot.log" 2>/dev/null || echo '<missing>'))"

    grep -q 'iw dev wlan0 scan freq .*5745.*2437' "$MOCK_LOGS/iw_scan.log" 2>/dev/null \
        || fail "expected iw scan using freqs 5745 and 2437 (got: $(cat "$MOCK_LOGS/iw_scan.log" 2>/dev/null || echo '<missing>'))"
    scnt=$(cat "$CASE_DIR/iw_scan_count" 2>/dev/null || echo 0)
    [ "$scnt" -eq 1 ] || fail "expected exactly 1 iw scan on immediate join, got $scnt"

    kill_case_daemons
    printf 'Sub-check 11 ok: auto joined immediately (join 10.42.0.1), single wifi down, no hostapd, freqs 5745 2437\n'
}

# ------------------------------------------------------------------------------
# Test 12: auto becomes Host on 5 GHz Ch 149 (and 2.4 GHz fallback) when absent
# ------------------------------------------------------------------------------
test_auto_becomes_host_when_absent() {
    # --- Sub-check 12a: 5 GHz Ch 149 host ---
    setup_case "test12a_auto_host_5g"
    printf '02:00:00:00:00:04\n' > "$MOCK_SYS/class/net/wlan0/address"
    cat > "$CASE_DIR/iw_scan_output" <<'SCANEOF'
BSS 02:00:00:00:00:20(on wlan0)
	freq: 5745
	SSID: BananaDS-MP-2
BSS 02:00:00:00:00:21(on wlan0)
	freq: 2437
	SSID: HomeWiFi
SCANEOF

    stdout_file="$CASE_DIR/auto.out"
    stderr_file="$CASE_DIR/auto.err"

    rc=0
    sh "$PATCHED_RUN" auto 10 >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "auto 10 (host 5g) failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    out_val=$(tr -d '\r\n' < "$stdout_file")
    [ "$out_val" = "host 10.42.0.1" ] || fail "expected stdout 'host 10.42.0.1', got '$out_val'"
    grep -Fxq 'PROGRESS:Looking for another handheld...' "$stderr_file" \
        || fail "expected 'PROGRESS:Looking for another handheld...' on stderr (got: $(cat "$stderr_file"))"
    grep -Fxq 'PROGRESS:Starting wireless room...' "$stderr_file" \
        || fail "expected 'PROGRESS:Starting wireless room...' on stderr (got: $(cat "$stderr_file"))"

    conf="$MOCK_RUN/hostapd.conf"
    [ -r "$conf" ] || fail "missing $conf"
    assert_file_has_line "$conf" "hw_mode=a"
    assert_file_has_line "$conf" "channel=149"
    grep -q '^udhcpd -f -a 200 ' "$MOCK_LOGS/udhcpd.log" \
        || fail "expected udhcpd started with -f -a 200 (got: $(cat "$MOCK_LOGS/udhcpd.log" 2>/dev/null || true))"

    state="$MOCK_RUN/state"
    assert_file_has_line "$state" "role=host"
    assert_file_has_line "$state" "band=5g"
    assert_file_has_line "$state" "channel=149"
    assert_file_has_line "$state" "ip=10.42.0.1"

    wd_cnt=$(grep -c '^wifi down$' "$MOCK_LOGS/wifi.log" 2>/dev/null || true)
    [ "$wd_cnt" -eq 1 ] || fail "expected wifi down exactly once, got $wd_cnt (log: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || true))"

    scnt=$(cat "$CASE_DIR/iw_scan_count" 2>/dev/null || echo 0)
    [ "$scnt" -eq 2 ] || fail "expected 2 iw scans (1 initial + 1 stagger for :04), got $scnt"
    last_scan_line=$(grep -n '^iw dev wlan0 scan ' "$MOCK_LOGS/events.log" | tail -n 1 | cut -d: -f1)
    first_hostapd_line=$(grep -n '^hostapd ' "$MOCK_LOGS/events.log" | head -n 1 | cut -d: -f1)
    [ -n "$last_scan_line" ] && [ -n "$first_hostapd_line" ] && [ "$last_scan_line" -lt "$first_hostapd_line" ] \
        || fail "expected all iw scans before hostapd (last_scan=$last_scan_line hostapd=$first_hostapd_line)"

    pre_hostapd_window=$(sed -n "${last_scan_line},${first_hostapd_line}p" "$MOCK_LOGS/events.log")
    printf '%s\n' "$pre_hostapd_window" | grep -Fxq 'ip link set wlan0 down' \
        || fail "expected 'ip link set wlan0 down' between last scan and hostapd (window: $pre_hostapd_window)"
    printf '%s\n' "$pre_hostapd_window" | grep -Fxq 'ip addr flush dev wlan0' \
        || fail "expected 'ip addr flush dev wlan0' between last scan and hostapd (window: $pre_hostapd_window)"
    if printf '%s\n' "$pre_hostapd_window" | grep -Eq '^ip (link set wlan0 up|addr (add|replace))'; then
        fail "premature ip commands ran between last scan and AP-ENABLED: $pre_hostapd_window"
    fi
    kill_case_daemons
    printf 'Sub-check 12a ok: auto became host on 5 GHz Ch 149 after initial+stagger scans, ignored BananaDS-MP-2\n'

    # --- Sub-check 12b: 2.4 GHz Ch 6 fallback when 5 GHz fails ---
    setup_case "test12b_auto_host_2g_fallback"
    printf '02:00:00:00:00:04\n' > "$MOCK_SYS/class/net/wlan0/address"
    printf 'fallback_5g\n' > "$CASE_DIR/hostapd_mode"

    stdout_file="$CASE_DIR/auto.out"
    stderr_file="$CASE_DIR/auto.err"

    rc=0
    sh "$PATCHED_RUN" auto 10 >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "auto 10 (fallback 2g) failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    out_val=$(tr -d '\r\n' < "$stdout_file")
    [ "$out_val" = "host 10.42.0.1" ] || fail "expected stdout 'host 10.42.0.1' on 2g fallback, got '$out_val'"
    assert_file_has_line "$MOCK_RUN/state" "role=host"
    assert_file_has_line "$MOCK_RUN/state" "band=2g"
    assert_file_has_line "$MOCK_RUN/state" "channel=6"
    assert_file_has_line "$MOCK_RUN/state" "ip=10.42.0.1"
    assert_file_has_line "$MOCK_RUN/hostapd.conf" "hw_mode=g"
    assert_file_has_line "$MOCK_RUN/hostapd.conf" "channel=6"
    wd_cnt=$(grep -c '^wifi down$' "$MOCK_LOGS/wifi.log" 2>/dev/null || true)
    [ "$wd_cnt" -eq 1 ] || fail "expected wifi down exactly once on 2g fallback, got $wd_cnt"

    kill_case_daemons
    printf 'Sub-check 12b ok: auto 2.4 GHz Ch 6 fallback succeeded (host 10.42.0.1, band=2g, channel=6)\n'
}

# ------------------------------------------------------------------------------
# Test 13: auto joins if BananaDS-MP appears during the MAC stagger window
# ------------------------------------------------------------------------------
test_auto_joins_during_stagger() {
    setup_case "test13_auto_join_stagger"
    printf '02:00:00:00:00:02\n' > "$MOCK_SYS/class/net/wlan0/address"
    printf '3\n' > "$CASE_DIR/iw_scan_match_on"
    printf 'COMPLETED\n' > "$CASE_DIR/wpa_cli_state"
    printf '5745\n' > "$CASE_DIR/wpa_cli_freq"
    printf '10.42.0.24\n' > "$CASE_DIR/udhcpc_ip"

    stdout_file="$CASE_DIR/auto.out"
    stderr_file="$CASE_DIR/auto.err"

    rc=0
    sh "$PATCHED_RUN" auto 10 >"$stdout_file" 2>"$stderr_file" || rc=$?
    [ "$rc" -eq 0 ] || fail "auto 10 (stagger join) failed with rc=$rc (stderr: $(cat "$stderr_file"))"

    out_val=$(tr -d '\r\n' < "$stdout_file")
    [ "$out_val" = "join 10.42.0.1" ] || fail "expected stdout 'join 10.42.0.1', got '$out_val'"
    [ ! -s "$MOCK_LOGS/hostapd.log" ] || fail "expected hostapd NOT to be invoked (got: $(cat "$MOCK_LOGS/hostapd.log"))"

    scnt=$(cat "$CASE_DIR/iw_scan_count" 2>/dev/null || echo 0)
    [ "$scnt" -eq 3 ] || fail "expected exactly 3 iw scans (stopped immediately on scan #3), got $scnt"
    assert_file_has_line "$MOCK_RUN/state" "role=join"
    assert_file_has_line "$MOCK_RUN/state" "host_ip=10.42.0.1"

    kill_case_daemons
    printf 'Sub-check 13 ok: auto joined on scan #3 during stagger window without starting hostapd\n'
}

# ------------------------------------------------------------------------------
# Test 14: Different MAC addresses produce deterministic different stagger windows
# ------------------------------------------------------------------------------
test_mac_stagger_determinism() {
    setup_case "test14_mac_stagger"
    # shellcheck source=/dev/null
    . "$PATCHED_LIB"

    for pair in \
        "02:00:00:00:00:00:1" \
        "02:00:00:00:00:01:2" \
        "02:00:00:00:00:02:3" \
        "02:00:00:00:00:03:4" \
        "aa:bb:cc:dd:ee:56:3" \
        "aa:bb:cc:dd:ee:63:4"; do
        mac=${pair%:*}
        want=${pair##*:}
        printf '%s\n' "$mac" > "$MOCK_SYS/class/net/wlan0/address"
        got1=$(mac_stagger_scans)
        got2=$(mac_stagger_scans)
        [ "$got1" = "$got2" ] || fail "mac_stagger_scans not deterministic for $mac: '$got1' vs '$got2'"
        [ "$got1" -ge 1 ] && [ "$got1" -le 4 ] || fail "mac_stagger_scans out of 1..4 for $mac: '$got1'"
        [ "$got1" = "$want" ] || fail "mac_stagger_scans($mac): expected $want, got '$got1'"
    done

    # Missing and malformed MAC fallback to 2.
    rm -f "$MOCK_SYS/class/net/wlan0/address"
    got=$(mac_stagger_scans)
    [ "$got" = "2" ] || fail "missing MAC expected fallback 2, got '$got'"
    for bad_mac in "" "not-a-mac" "ab" "02:00:00:00:00:ZZ" "02:00:00:00:00"; do
        printf '%s\n' "$bad_mac" > "$MOCK_SYS/class/net/wlan0/address"
        got=$(mac_stagger_scans)
        [ "$got" = "2" ] || fail "malformed MAC '$bad_mac' expected fallback 2, got '$got'"
    done
    printf 'Sub-check 14a ok: mac_stagger_scans unit checks (00..03, 56, 63, missing/malformed fallback=2) verified\n'

    # End-to-end: two different MACs produce different total iw scan counts before becoming host.
    setup_case "test14b_mac_e2e_a"
    printf '02:00:00:00:00:00\n' > "$MOCK_SYS/class/net/wlan0/address"
    rc=0
    sh "$PATCHED_RUN" auto 10 >"$CASE_DIR/auto.out" 2>"$CASE_DIR/auto.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "auto 10 (MAC :00) failed with rc=$rc (stderr: $(cat "$CASE_DIR/auto.err"))"
    [ "$(tr -d '\r\n' < "$CASE_DIR/auto.out")" = "host 10.42.0.1" ] || fail "expected host 10.42.0.1 for MAC :00"
    scnt_a=$(cat "$CASE_DIR/iw_scan_count" 2>/dev/null || echo 0)
    kill_case_daemons

    setup_case "test14c_mac_e2e_b"
    printf '02:00:00:00:00:03\n' > "$MOCK_SYS/class/net/wlan0/address"
    rc=0
    sh "$PATCHED_RUN" auto 10 >"$CASE_DIR/auto.out" 2>"$CASE_DIR/auto.err" || rc=$?
    [ "$rc" -eq 0 ] || fail "auto 10 (MAC :03) failed with rc=$rc (stderr: $(cat "$CASE_DIR/auto.err"))"
    [ "$(tr -d '\r\n' < "$CASE_DIR/auto.out")" = "host 10.42.0.1" ] || fail "expected host 10.42.0.1 for MAC :03"
    scnt_b=$(cat "$CASE_DIR/iw_scan_count" 2>/dev/null || echo 0)
    kill_case_daemons

    [ "$scnt_a" -eq 2 ] || fail "expected 2 scans for MAC :00 (1 initial + 1 stagger), got $scnt_a"
    [ "$scnt_b" -eq 5 ] || fail "expected 5 scans for MAC :03 (1 initial + 4 stagger), got $scnt_b"
    [ "$scnt_a" -ne "$scnt_b" ] || fail "expected distinct scan counts for MAC :00 and :03"
    printf 'Sub-check 14b ok: end-to-end auto scan counts differ by MAC (:00 -> %s, :03 -> %s)\n' "$scnt_a" "$scnt_b"
}

# ------------------------------------------------------------------------------
# Test 15: mp-hotspot cancel during auto scan/stagger exits 130 and restores Wi-Fi
# ------------------------------------------------------------------------------
test_auto_cancel_restores_wifi() {
    setup_case "test15_auto_cancel"
    printf '99999\n' > "$MOCK_RUN_BASE/wpa.pid"
    printf '0.15\n' > "$CASE_DIR/real_sleep_sec"
    printf '02:00:00:00:00:03\n' > "$MOCK_SYS/class/net/wlan0/address"

    stdout_file="$CASE_DIR/auto.out"
    stderr_file="$CASE_DIR/auto.err"

    sh "$PATCHED_RUN" auto 30 >"$stdout_file" 2>"$stderr_file" &
    op_pid=$!

    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/op.pid" ] && [ -f "$MOCK_RUN/was_wifi" ] && [ -s "$MOCK_LOGS/iw_scan.log" ]; then
            break
        fi
        kill -0 "$op_pid" 2>/dev/null || break
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done

    if [ ! -f "$MOCK_RUN/op.pid" ] || [ ! -f "$MOCK_RUN/was_wifi" ] || [ ! -s "$MOCK_LOGS/iw_scan.log" ]; then
        kill_pid "$op_pid"
        wait "$op_pid" 2>/dev/null || :
        kill_case_daemons
        fail "auto did not enter scan/stagger window (stderr: $(cat "$stderr_file" 2>/dev/null || true))"
    fi

    cancel_rc=0
    sh "$PATCHED_RUN" cancel || cancel_rc=$?
    [ "$cancel_rc" -eq 0 ] || fail "mp-hotspot cancel returned rc=$cancel_rc"

    rc=0
    wait "$op_pid" || rc=$?
    [ "$rc" -eq 130 ] || fail "auto cancel expected rc=130, got rc=$rc (stderr: $(cat "$stderr_file"))"
    [ ! -s "$MOCK_LOGS/hostapd.log" ] || fail "expected hostapd never started on auto cancel"
    [ ! -d "$MOCK_RUN" ] || fail "expected $MOCK_RUN removed on auto cancel"
    assert_file_has_line "$MOCK_LOGS/iw.log" "iw dev wlan0 set type managed"
    wait_for_line "$MOCK_LOGS/wifi.log" "wifi up" 20 \
        || fail "expected 'wifi up' restored on auto cancel (got: $(cat "$MOCK_LOGS/wifi.log" 2>/dev/null || echo '<missing>'))"
    grep -q 'mp-hotspot: cancelled' "$stderr_file" \
        || fail "expected 'mp-hotspot: cancelled' on stderr (got: $(cat "$stderr_file"))"

    kill_case_daemons
    printf 'Sub-check 15 ok: cancel during auto scan/stagger -> rc=130, no hostapd, managed + wifi up restored\n'
}

PASS_COUNT=0
FAIL_COUNT=0

run_test() {
    test_name=$1
    test_fn=$2
    out_file="$TMP_ROOT/test_output.$$"

    if ( "$test_fn" ) >"$out_file" 2>&1; then
        PASS_COUNT=$((PASS_COUNT + 1))
        printf 'PASS: %s\n' "$test_name"
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf 'FAIL: %s\n' "$test_name"
    fi
    if [ -s "$out_file" ]; then
        sed 's/^/  /' "$out_file"
    fi
    rm -f "$out_file"
}

run_test "1. 5 GHz primary AP config & no premature IP before AP-ENABLED" test_host_up_5g_primary
run_test "2. Automatic 2.4 GHz fallback when 5 GHz fails" test_host_up_2g_fallback
run_test "3. chan_to_freq() unit checks + join-up dual-band scan_freq" test_chan_to_freq_and_join_up
run_test "4. find_bin() prefers system paths over /data/banana/mp/bin" test_find_bin_precedence
run_test "5. cancel exits 130 cleanly for join-up and host-up" test_cancel_exits_130
run_test "6. down restores managed mode + home Wi-Fi (idempotent)" test_down_restores_managed_and_wifi
run_test "7. failure and cancel traps auto-restore home Wi-Fi and managed mode" test_failure_and_cancel_restore_wifi
run_test "8. join-up logs entry and failure paths to mp-hotspot.log" test_join_up_logs_entry_and_failures
run_test "9. wifi stops active hotspot before launching wpa_supplicant" test_wifi_stops_active_hotspot
run_test "10. sleep.d/10-wifi pre handles in-flight host-up (was_wifi) and stray hostapd" test_sleep_hook_pre_hotspot
run_test "11. auto joins immediately when BananaDS-MP is visible on initial scan" test_auto_joins_immediately
run_test "12. auto becomes Host on 5 GHz Ch 149 (and 2.4 GHz fallback) when absent" test_auto_becomes_host_when_absent
run_test "13. auto joins if BananaDS-MP appears during the MAC stagger window" test_auto_joins_during_stagger
run_test "14. Different MAC addresses produce deterministic different stagger windows" test_mac_stagger_determinism
run_test "15. mp-hotspot cancel during auto scan/stagger exits 130 and restores Wi-Fi" test_auto_cancel_restores_wifi

printf '\nSummary: %s passed, %s failed\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
