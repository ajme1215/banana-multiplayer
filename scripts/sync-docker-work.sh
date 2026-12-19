#!/bin/bash
# Sync Windows-hosted BananaLinux / pixelado-cores checkouts into the Linux
# Docker volume (/work/src) and restore POSIX symlinks (git mode 120000) and
# executable bits (git mode 100755) that Windows NTFS / core.symlinks=false
# checkouts flatten.
#
# Usage (inside banana-buildroot:trixie as builder):
#   /work/scripts/sync-docker-work.sh [--sync] [--fix-only]
#
#   --sync      Rsync /host/BananaLinux and /host/pixelado-cores into /work/src,
#               strip CRLF from text files, then restore mode-120000 symlinks
#               and mode-100755 executable bits.
#   --fix-only  Skip rsync; restore mode-120000 symlinks and mode-100755 bits
#               in-place inside /work/src and clear stale non-symlinks in
#               /work/output/*/target. (Default when /host is not mounted.)
set -euo pipefail

MODE="auto"
for arg in "$@"; do
    case "$arg" in
        --sync) MODE="sync" ;;
        --fix-only) MODE="fix-only" ;;
        -h|--help)
            sed -n '2,16p' "$0"
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            exit 2
            ;;
    esac
done

HOST_DIR="${HOST_DIR:-/host}"
WORK_SRC="${WORK_SRC:-/work/src}"
WORK_OUT="${WORK_OUT:-/work/output}"

if [ "$MODE" = "auto" ]; then
    if [ -d "$HOST_DIR/BananaLinux" ]; then
        MODE="sync"
    else
        MODE="fix-only"
    fi
fi

# Strip CR bytes from non-binary files in a directory tree (skipping .git and symlinks).
strip_crlf_tree() {
    local root="$1"
    local f tmp
    while IFS= read -r -d '' f; do
        if LC_ALL=C grep -q $'\r' "$f" 2>/dev/null; then
            if ! LC_ALL=C grep -q $'\0' "$f" 2>/dev/null; then
                case "$(file -b --mime-encoding "$f" 2>/dev/null || true)" in
                    *binary*) ;;
                    *)
                        tmp="${f}.lf.$$"
                        tr -d '\r' < "$f" > "$tmp"
                        chmod --reference="$f" "$tmp" 2>/dev/null || true
                        mv -f "$tmp" "$f"
                        ;;
                esac
            fi
        fi
    done < <(find "$root" -path '*/.git' -prune -o -type f -print0)
}

# Restore mode-120000 symlinks and mode-100755 executable bits for a git repo
# and any nested git submodules (mode 160000).
restore_git_modes_recursive() {
    local repo="$1"
    local line mode path target actual rel tgt
    [ -d "$repo/.git" ] || [ -f "$repo/.git" ] || return 0

    git -C "$repo" config core.symlinks true 2>/dev/null || true
    git -C "$repo" config core.ignorecase false 2>/dev/null || true

    while IFS= read -r line; do
        mode="${line%% *}"
        path="${line#*$'\t'}"
        [ -n "$path" ] || continue

        case "$mode" in
            120000)
                target="$(git -C "$repo" show "HEAD:$path" | tr -d '\r\n')"
                rm -f "$repo/$path"
                ln -sfn "$target" "$repo/$path"
                actual="$(readlink "$repo/$path")"
                if [ "$actual" != "$target" ]; then
                    echo "ERROR: symlink mismatch for $repo/$path: got '$actual', want '$target'" >&2
                    exit 1
                fi
                echo "[symlink] $repo/$path -> $actual"

                # Remove any stale flattened regular file in Buildroot target/ trees.
                case "$path" in
                    system/rootfs/*)
                        rel="${path#system/rootfs/}"
                        for tgt in "$WORK_OUT"/*/target; do
                            [ -d "$tgt" ] || continue
                            if [ -e "$tgt/$rel" ] && [ ! -L "$tgt/$rel" ]; then
                                rm -f "$tgt/$rel"
                                echo "[cleanup] removed stale non-symlink $tgt/$rel"
                            fi
                        done
                        ;;
                esac
                ;;
            100755)
                if [ -f "$repo/$path" ] && [ ! -L "$repo/$path" ]; then
                    chmod 0755 "$repo/$path"
                fi
                ;;
            160000)
                if [ -d "$repo/$path" ]; then
                    restore_git_modes_recursive "$repo/$path"
                fi
                ;;
        esac
    done < <(git -C "$repo" ls-files -s)
}

if [ "$MODE" = "sync" ]; then
    echo "=== Syncing Windows checkout from $HOST_DIR into $WORK_SRC ==="
    mkdir -p "$WORK_SRC"
    for name in BananaLinux pixelado-cores; do
        if [ -d "$HOST_DIR/$name" ]; then
            echo "--- rsync $name ---"
            rsync -a --delete \
                --exclude='output/' \
                --exclude='.buildroot/' \
                "$HOST_DIR/$name/" "$WORK_SRC/$name/"
            echo "--- normalize LF in $name ---"
            strip_crlf_tree "$WORK_SRC/$name"
        fi
    done
fi

echo "=== Restoring git mode-120000 symlinks and mode-100755 executable bits ==="
for name in BananaLinux pixelado-cores; do
    if [ -d "$WORK_SRC/$name" ]; then
        restore_git_modes_recursive "$WORK_SRC/$name"
    fi
done

# Ensure untracked/modified DS multiplayer rootfs helpers stay 0755.
for s in run-nds-mp mp-hotspot mp-usb; do
    p="$WORK_SRC/BananaLinux/system/rootfs/usr/libexec/banana/$s"
    if [ -f "$p" ]; then
        chmod 0755 "$p"
    fi
done

echo "=== Done ==="
