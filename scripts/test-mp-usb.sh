#!/bin/sh
# Pure POSIX /bin/sh test harness for BananaLinux mp-usb.
# Exercises BananaLinux/system/rootfs/usr/libexec/banana/mp-usb using temporary
# patched copies and mocked sysfs/dmesg/PATH fixtures without root and without
# touching BananaLinux/ or the host system.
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
MP_USB_SRC="${MP_USB_SRC:-$REPO_ROOT/BananaLinux/system/rootfs/usr/libexec/banana/mp-usb}"

if [ ! -r "$MP_USB_SRC" ]; then
    printf 'ERROR: mp-usb not found at %s\n' "$MP_USB_SRC" >&2
    exit 2
fi

# Verify mp-usb itself has valid POSIX sh syntax before testing.
sh -n "$MP_USB_SRC"

REAL_SLEEP=$(command -v sleep)
BASE_TMP=${TMPDIR:-/tmp}
BASE_TMP=${BASE_TMP%/}
TMP_ROOT=$(mktemp -d "$BASE_TMP/test-mp-usb.XXXXXX")

cleanup() {
    rm -rf "$TMP_ROOT"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

fail() {
    printf 'ASSERTION FAILED: %s\n' "$1" >&2
    exit 1
}

# Prepare an isolated fixture root, mock bin/ on PATH, and patched temp copies
# of mp-usb (executable + sourceable library without the top-level CLI case).
setup_case() {
    case_name=$1
    CASE_DIR="$TMP_ROOT/$case_name"
    MOCK_SYS="$CASE_DIR/sys"
    MOCK_RUN="$CASE_DIR/run/banana/mp-usb"
    MOCK_LIB_MODULES="$CASE_DIR/lib/modules"
    MOCK_ETC="$CASE_DIR/etc"
    MOCK_BIN="$CASE_DIR/bin"
    MOCK_LOGS="$CASE_DIR/logs"
    MOCK_DMESG="$CASE_DIR/dmesg.log"
    PATCHED_RUN="$CASE_DIR/mp-usb"
    PATCHED_LIB="$CASE_DIR/mp-usb.lib"

    mkdir -p "$MOCK_SYS/class/net" "$MOCK_SYS/class/udc" "$MOCK_SYS/module" \
        "$MOCK_LIB_MODULES/$(uname -r)/kernel/drivers/usb/gadget/legacy" \
        "$MOCK_ETC" "$MOCK_BIN" "$MOCK_LOGS"

    : > "$MOCK_LIB_MODULES/$(uname -r)/kernel/drivers/usb/gadget/legacy/g_ether.ko"
    printf 'a1b2c3d4e5f60708090a0b0c0d0e0f10\n' > "$MOCK_ETC/machine-id"
    : > "$MOCK_DMESG"

    # Patch hardcoded system paths into the temporary copies only.
    tr -d '\r' < "$MP_USB_SRC" | sed \
        -e "s|/run/banana/mp-usb|$MOCK_RUN|g" \
        -e "s|/sys/|$MOCK_SYS/|g" \
        -e "s|/lib/modules|$MOCK_LIB_MODULES|g" \
        -e "s|/etc/machine-id|$MOCK_ETC/machine-id|g" \
        > "$PATCHED_RUN"
    chmod +x "$PATCHED_RUN"

    awk '/^case /{exit} {print}' "$PATCHED_RUN" > "$PATCHED_LIB"

    # Mock dmesg
    cat > "$MOCK_BIN/dmesg" <<EOF
#!/bin/sh
cat "$MOCK_DMESG" 2>/dev/null || true
EOF

    # Mock modprobe
    cat > "$MOCK_BIN/modprobe" <<EOF
#!/bin/sh
printf 'modprobe %s\n' "\$*" >> "$MOCK_LOGS/modprobe.log"
if [ "\${1:-}" = "-r" ] && [ "\${2:-}" = "g_ether" ]; then
    rm -rf "$MOCK_SYS/module/g_ether"
    exit 0
fi
if [ "\${1:-}" = "g_ether" ]; then
    cnt=0
    if [ -r "$CASE_DIR/modprobe_load_count" ]; then
        cnt=\$(cat "$CASE_DIR/modprobe_load_count")
    fi
    cnt=\$((cnt + 1))
    printf '%s\n' "\$cnt" > "$CASE_DIR/modprobe_load_count"
    mkdir -p "$MOCK_SYS/module/g_ether"
    if [ -r "$CASE_DIR/ep0out_fail_attempts" ]; then
        for n in \$(cat "$CASE_DIR/ep0out_fail_attempts"); do
            if [ "\$n" = "\$cnt" ]; then
                printf '[   12.345678] dwc3 fcc00000.usb: failed to enable ep0out\n' >> "$MOCK_DMESG"
                break
            fi
        done
    fi
    exit 0
fi
exit 0
EOF

    # Mock sleep (instant by default; short real sleep when real_sleep_sec is set)
    cat > "$MOCK_BIN/sleep" <<EOF
#!/bin/sh
printf 'sleep %s\n' "\$*" >> "$MOCK_LOGS/sleep.log"
if [ -r "$CASE_DIR/real_sleep_sec" ]; then
    sec=\$(cat "$CASE_DIR/real_sleep_sec")
    "$REAL_SLEEP" "\$sec" 2>/dev/null || "$REAL_SLEEP" 1
fi
exit 0
EOF

    # Mock ip, ping, mount so host networking/mounts are never touched
    cat > "$MOCK_BIN/ip" <<EOF
#!/bin/sh
printf 'ip %s\n' "\$*" >> "$MOCK_LOGS/ip.log"
exit 0
EOF

    cat > "$MOCK_BIN/ping" <<EOF
#!/bin/sh
printf 'ping %s\n' "\$*" >> "$MOCK_LOGS/ping.log"
exit 1
EOF

    cat > "$MOCK_BIN/mount" <<EOF
#!/bin/sh
printf 'mount %s\n' "\$*" >> "$MOCK_LOGS/mount.log"
exit 1
EOF

    chmod +x "$MOCK_BIN/dmesg" "$MOCK_BIN/modprobe" "$MOCK_BIN/sleep" \
        "$MOCK_BIN/ip" "$MOCK_BIN/ping" "$MOCK_BIN/mount"

    PATH="$MOCK_BIN:$PATH"
    export PATH
}

# ------------------------------------------------------------------------------
# Test 1: find_host_peer_if() ignores local g_ether (usb0) and picks cdc_ether (usb1)
# ------------------------------------------------------------------------------
test_find_host_peer_if() {
    setup_case "test1_find_host_peer_if"
    # shellcheck source=/dev/null
    . "$PATCHED_LIB"

    mkdir -p \
        "$MOCK_SYS/bus/sdio/drivers/brcmfmac" \
        "$MOCK_SYS/bus/usb/drivers/g_ether" \
        "$MOCK_SYS/bus/usb/drivers/cdc_ether" \
        "$MOCK_SYS/class/net/lo" \
        "$MOCK_SYS/class/net/wlan0/device" \
        "$MOCK_SYS/class/net/usb0/device"

    ln -s "../../../../bus/sdio/drivers/brcmfmac" "$MOCK_SYS/class/net/wlan0/device/driver"
    ln -s "../../../../bus/usb/drivers/g_ether" "$MOCK_SYS/class/net/usb0/device/driver"

    # Sub-check 1a: with only lo, wlan0, and local g_ether usb0, no host peer is found.
    rc=0
    out=$(find_host_peer_if) || rc=$?
    [ "$rc" -ne 0 ] || fail "expected find_host_peer_if to ignore g_ether usb0, got rc=0 out='$out'"
    [ -z "$out" ] || fail "expected empty output with only g_ether usb0, got '$out'"
    printf 'Sub-check 1a ok: ignored local g_ether (usb0) when no peer present\n'

    # Sub-check 1b: add incoming cdc_ether usb1 alongside g_ether usb0.
    mkdir -p "$MOCK_SYS/class/net/usb1/device"
    ln -s "../../../../bus/usb/drivers/cdc_ether" "$MOCK_SYS/class/net/usb1/device/driver"

    rc=0
    out=$(find_host_peer_if) || rc=$?
    [ "$rc" -eq 0 ] || fail "expected find_host_peer_if to succeed with cdc_ether usb1, got rc=$rc"
    [ "$out" = "usb1" ] || fail "expected 'usb1', got '$out'"
    printf 'Sub-check 1b ok: skipped g_ether (usb0) and picked incoming cdc_ether (usb1)\n'
}

# ------------------------------------------------------------------------------
# Test 2: set_usb_role() skips writing when role/mode already matches device,
#         and writes when current role differs.
# ------------------------------------------------------------------------------
test_set_usb_role() {
    setup_case "test2_set_usb_role"
    # shellcheck source=/dev/null
    . "$PATCHED_LIB"

    ref_file="$CASE_DIR/mtime.ref"
    : > "$ref_file"
    touch -t 202001010000.00 "$ref_file"

    # --- Part A: /sys/class/usb_role/*/role ---
    role_dir="$MOCK_SYS/class/usb_role/fcc00000.usb-role-switch"
    role_file="$role_dir/role"
    mkdir -p "$role_dir"

    # Sub-check 2a: role already matches 'device' -> must NOT write file or sleep.
    printf 'device\n' > "$role_file"
    touch -t 202001010000.00 "$role_file"
    rm -f "$MOCK_LOGS/sleep.log"

    rc=0
    set_usb_role device || rc=$?
    [ "$rc" -eq 0 ] || fail "set_usb_role device (already device) returned rc=$rc"

    newer=$(find "$role_file" -newer "$ref_file")
    [ -z "$newer" ] || fail "role file mtime changed even though role already matched 'device'"
    [ ! -s "$MOCK_LOGS/sleep.log" ] || fail "sleep was called even though role write should have been skipped"
    cur=$(tr -d ' \t\r\n' < "$role_file")
    [ "$cur" = "device" ] || fail "unexpected role content '$cur'"
    printf 'Sub-check 2a ok: usb_role already device -> no write (mtime unchanged, no sleep)\n'

    # Sub-check 2b: role differs ('host') -> MUST write 'device' and sleep 0.5.
    printf 'host\n' > "$role_file"
    touch -t 202001010000.00 "$role_file"
    rm -f "$MOCK_LOGS/sleep.log"

    rc=0
    set_usb_role device || rc=$?
    [ "$rc" -eq 0 ] || fail "set_usb_role device (from host) returned rc=$rc"

    newer=$(find "$role_file" -newer "$ref_file")
    [ -n "$newer" ] || fail "role file mtime did NOT change when role differed ('host' -> 'device')"
    cur=$(tr -d ' \t\r\n' < "$role_file")
    [ "$cur" = "device" ] || fail "expected role file to be updated to 'device', got '$cur'"
    grep -q '^sleep 0\.5$' "$MOCK_LOGS/sleep.log" 2>/dev/null || fail "expected 'sleep 0.5' after role write"
    printf 'Sub-check 2b ok: usb_role was host -> wrote device (mtime updated, sleep 0.5 logged)\n'

    # --- Part B: fallback /sys/kernel/debug/usb/*.usb/mode ---
    rm -rf "$MOCK_SYS/class/usb_role"
    mode_dir="$MOCK_SYS/kernel/debug/usb/fcc00000.usb"
    mode_file="$mode_dir/mode"
    mkdir -p "$mode_dir"

    # Sub-check 2c: debugfs mode already matches 'device' -> must NOT write.
    printf 'device\n' > "$mode_file"
    touch -t 202001010000.00 "$mode_file"
    rm -f "$MOCK_LOGS/sleep.log"

    rc=0
    set_usb_role device || rc=$?
    [ "$rc" -eq 0 ] || fail "set_usb_role device (debugfs already device) returned rc=$rc"

    newer=$(find "$mode_file" -newer "$ref_file")
    [ -z "$newer" ] || fail "debugfs mode file mtime changed even though mode already matched 'device'"
    [ ! -s "$MOCK_LOGS/sleep.log" ] || fail "sleep was called even though debugfs mode write should have been skipped"
    printf 'Sub-check 2c ok: debugfs mode already device -> no write (mtime unchanged, no sleep)\n'

    # Sub-check 2d: debugfs mode differs ('otg') -> MUST write 'device'.
    printf 'otg\n' > "$mode_file"
    touch -t 202001010000.00 "$mode_file"
    rm -f "$MOCK_LOGS/sleep.log"

    rc=0
    set_usb_role device || rc=$?
    [ "$rc" -eq 0 ] || fail "set_usb_role device (debugfs otg -> device) returned rc=$rc"

    newer=$(find "$mode_file" -newer "$ref_file")
    [ -n "$newer" ] || fail "debugfs mode file mtime did NOT change when mode differed ('otg' -> 'device')"
    cur=$(tr -d ' \t\r\n' < "$mode_file")
    [ "$cur" = "device" ] || fail "expected debugfs mode to be updated to 'device', got '$cur'"
    grep -q '^sleep 0\.5$' "$MOCK_LOGS/sleep.log" 2>/dev/null || fail "expected 'sleep 0.5' after debugfs mode write"
    printf 'Sub-check 2d ok: debugfs mode was otg -> wrote device (mtime updated, sleep 0.5 logged)\n'
}

# ------------------------------------------------------------------------------
# Test 3: load_gadget() detects 'failed to enable ep0out' increment in dmesg
#         and retries cleanly (modprobe -r g_ether + retry modprobe g_ether).
# ------------------------------------------------------------------------------
test_load_gadget_ep0out_retry() {
    setup_case "test3_load_gadget_ep0out"
    # shellcheck source=/dev/null
    . "$PATCHED_LIB"

    mkdir -p "$MOCK_RUN" "$MOCK_SYS/class/usb_role/fcc00000.usb-role-switch"
    printf 'device\n' > "$MOCK_SYS/class/usb_role/fcc00000.usb-role-switch/role"

    # Seed 1 pre-existing ep0out error so we verify increment detection (1 -> 2),
    # not merely non-zero count.
    printf '[    1.000000] dwc3 fcc00000.usb: failed to enable ep0out\n' > "$MOCK_DMESG"
    # Trigger a new ep0out error on attempt #1 only; attempt #2 succeeds cleanly.
    printf '1\n' > "$CASE_DIR/ep0out_fail_attempts"

    rc=0
    load_gadget || rc=$?
    [ "$rc" -eq 0 ] || fail "expected load_gadget to succeed on retry, got rc=$rc"

    [ -d "$MOCK_SYS/module/g_ether" ] || fail "expected g_ether module to be loaded after retry"

    expected_log="$CASE_DIR/expected_modprobe.log"
    cat > "$expected_log" <<'EOF'
modprobe g_ether host_addr=02:42:a1:b2:c3:d4 dev_addr=06:42:a1:b2:c3:d4
modprobe -r g_ether
modprobe g_ether host_addr=02:42:a1:b2:c3:d4 dev_addr=06:42:a1:b2:c3:d4
EOF

    if ! diff -u "$expected_log" "$MOCK_LOGS/modprobe.log" >/dev/null 2>&1; then
        printf 'Expected modprobe sequence:\n' >&2
        cat "$expected_log" >&2
        printf 'Actual modprobe sequence:\n' >&2
        cat "$MOCK_LOGS/modprobe.log" >&2
        fail "modprobe retry sequence did not match expected load -> unload -> reload"
    fi
    printf 'Sub-check 3a ok: detected ep0out increment (1->2), ran modprobe -r g_ether, succeeded on retry\n'

    # Sub-check 3b: persistent ep0out on all 3 attempts (0, 1, 2) fails cleanly.
    rm -rf "$MOCK_SYS/module/g_ether" "$CASE_DIR/modprobe_load_count" "$MOCK_LOGS/modprobe.log"
    printf '1 2 3\n' > "$CASE_DIR/ep0out_fail_attempts"

    err_file="$CASE_DIR/exhaust.err"
    rc=0
    load_gadget 2>"$err_file" || rc=$?
    [ "$rc" -eq 1 ] || fail "expected load_gadget to return 1 after exhausting retries, got rc=$rc"
    grep -q 'failed to enable ep0out after retries' "$err_file" \
        || fail "missing retry-exhaustion error message: $(cat "$err_file")"
    [ ! -d "$MOCK_SYS/module/g_ether" ] || fail "g_ether should be unloaded after exhausting retries"
    unload_cnt=$(grep -c '^modprobe -r g_ether$' "$MOCK_LOGS/modprobe.log" || true)
    [ "$unload_cnt" -eq 3 ] || fail "expected 3 'modprobe -r g_ether' calls on full exhaustion, got $unload_cnt"
    printf 'Sub-check 3b ok: persistent ep0out across all 3 attempts failed cleanly with rc=1\n'
}

# ------------------------------------------------------------------------------
# Test 4: auto-up honors /run/banana/mp-usb/cancel (exits with code 130)
# ------------------------------------------------------------------------------
test_auto_up_cancel() {
    setup_case "test4_auto_up_cancel"

    mkdir -p "$MOCK_SYS/class/usb_role/fcc00000.usb-role-switch"
    printf 'device\n' > "$MOCK_SYS/class/usb_role/fcc00000.usb-role-switch/role"
    printf '0.05\n' > "$CASE_DIR/real_sleep_sec"

    stdout_file="$CASE_DIR/auto-up.out"
    stderr_file="$CASE_DIR/auto-up.err"

    sh "$PATCHED_RUN" auto-up 15 >"$stdout_file" 2>"$stderr_file" &
    auto_pid=$!

    # Wait until initial bring_down_all finished, auto.pid was written, and
    # load_gadget loaded g_ether.
    waited=0
    while [ "$waited" -lt 100 ]; do
        if [ -f "$MOCK_RUN/auto.pid" ] && [ -d "$MOCK_SYS/module/g_ether" ]; then
            break
        fi
        if ! kill -0 "$auto_pid" 2>/dev/null; then
            break
        fi
        "$REAL_SLEEP" 0.05 2>/dev/null || "$REAL_SLEEP" 1
        waited=$((waited + 1))
    done

    if [ ! -f "$MOCK_RUN/auto.pid" ] || [ ! -d "$MOCK_SYS/module/g_ether" ]; then
        kill "$auto_pid" 2>/dev/null || :
        wait "$auto_pid" 2>/dev/null || :
        fail "auto-up did not reach polling loop (stderr: $(cat "$stderr_file" 2>/dev/null || true))"
    fi

    # Create the patched /run/banana/mp-usb/cancel sentinel file.
    : > "$MOCK_RUN/cancel"

    rc=0
    wait "$auto_pid" || rc=$?

    [ "$rc" -eq 130 ] || fail "expected auto-up to exit with 130 on cancel, got rc=$rc (stderr: $(cat "$stderr_file"))"
    grep -q 'mp-usb: cancelled' "$stderr_file" \
        || fail "expected 'mp-usb: cancelled' on stderr, got: $(cat "$stderr_file")"
    [ ! -d "$MOCK_RUN" ] || fail "expected bring_down_all to remove state dir $MOCK_RUN on cancel"
    [ ! -d "$MOCK_SYS/module/g_ether" ] || fail "expected g_ether to be unloaded on cancel"
    grep -q '^modprobe -r g_ether$' "$MOCK_LOGS/modprobe.log" \
        || fail "expected modprobe -r g_ether during cancel cleanup"

    printf 'Verified: auto-up exited with rc=130, printed "mp-usb: cancelled", unloaded g_ether, and removed state dir\n'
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

run_test "1. find_host_peer_if ignores g_ether (usb0) and picks cdc_ether (usb1)" test_find_host_peer_if
run_test "2. set_usb_role skips write when already device and writes when differing" test_set_usb_role
run_test "3. load_gadget detects ep0out dmesg increment and retries cleanly" test_load_gadget_ep0out_retry
run_test "4. auto-up honors /run/banana/mp-usb/cancel (exit 130)" test_auto_up_cancel

printf '\nSummary: %s passed, %s failed\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
