# Track B Handoff & Next-Step Guide

> **Status:** Track B Buildroot universal image (`make universal`, `slot b` update `banana-universal-0.7.0.update.tar`) **built, verified in `rootfs.squashfs`, and live-verified on two `rgds-plus` handhelds** — including passwordless SSH, all 4 mode-`120000` symlinks, `/root` `0700`, native `hostapd`/`iw`/`udhcpd`, `pixelado-core-bananads`, `g_ether`, and hitch-free direct USB-C Mario Kart DS multiplayer (~0.67 ms ping, 0% packet loss).

---

## 1. Built Artifacts (`dist/`, gitignored)

| Artifact | Size | SHA-256 |
|---|---|---|
| `dist/banana-universal.img.gz` | 207,426,383 B (~197.8 MB) | `A33C20E628C6CFF3A313EFC0745C00761B15444B97784CF0257026C912D8EFE8` |
| `dist/banana-universal-0.7.0.update.tar` | 208,568,320 B (~198.9 MB) | `6F2DE61D87304AE3B96261748A8C434FA0E78A8691CC919B2E42D1683EF4DE7F` |

### Verified Image Contents (No `/data/banana/mp/` Bind-Mount Needed)
- **Rootfs symlinks & permissions (verified directly in packed `rootfs.squashfs` via `unsquashfs -ll` and live on `rgds-plus`):**
  - `/etc/asound.conf -> /run/banana/asound.conf`
  - `/etc/machine-id -> /run/banana/machine-id`
  - `/root` (`drwx------` / `0700`) and `/root/.ssh -> /run/banana/ssh` (passwordless SSH verified live)
  - `/usr/lib/libtheoradec.so.1 -> libtheoradec.so.2`
- **Rootfs binaries & scripts (all `0755`, pure LF):**
  - `/usr/bin/pixelado-core-bananads` (5.10 MB; `libenet` 1.3.18 statically linked; `NEEDED`: `libdrm.so.2`, `libasound.so.2`, `libstdc++.so.6`, `libm.so.6`, `libgcc_s.so.1`, `libc.so.6`)
  - `/usr/bin/bananads` (4.76 MB — stock single-player untouched)
  - `/usr/bin/banana-ui` (4.76 MB — compiled with Track A `ui/src/settings_mp.cpp`)
  - `/usr/sbin/hostapd` (1.01 MB), `/usr/sbin/iw` (303 KB), `/usr/sbin/udhcpd -> ../../bin/busybox`
  - `/usr/libexec/banana/run-nds-mp`, `/usr/libexec/banana/mp-hotspot`, `/usr/libexec/banana/mp-usb`
- **BusyBox `1.37.0`:** `CONFIG_UDHCPD=y`, `CONFIG_FEATURE_UDHCPD_WRITE_LEASES_EARLY=y`, `CONFIG_FEATURE_UDHCPD_BASE_IP_ON_MAC=y`.
- **Kernel `7.2.7-banana`:**
  - `CONFIG_USB_GADGET=y`
  - `CONFIG_USB_NET_CDCETHER=y` (Host side, built in)
  - `CONFIG_USB_ETH=m` (`/lib/modules/7.2.7-banana/kernel/drivers/usb/gadget/legacy/g_ether.ko`)
  - `CONFIG_USB_CONFIGFS=y`, `CONFIG_USB_CONFIGFS_ECM=y`, `CONFIG_USB_F_ECM=y` (built in via Kconfig select)
  - `usb_f_ecm_subset.ko` present in `/lib/modules/7.2.7-banana/kernel/drivers/usb/gadget/function/`
- **Compiled Device Trees (both bundled in image + update tar):**
  - `rk3568-anbernic-rg-ds.dtb`: `otg-port` (`&usb2phy0_otg`) has `phy-supply = <0xc4>;` (`&otg_switch`)
  - `rk3568-anbernic-rg-ds-plus.dtb`: `otg-port` (`&usb2phy0_otg`) has `phy-supply = <0xcd>;` (`&otg_switch`)

---

## 2. Live-Verified `rgds-plus` Hardware Milestone & USB Port Map

Both `rgds-plus` handhelds were updated to the native Track B `slot b` image (`banana-universal-0.7.0.update.tar`, SHA-256 `6F2DE61D87304AE3B96261748A8C434FA0E78A8691CC919B2E42D1683EF4DE7F`) and verified end-to-end:
- Passwordless SSH, all 4 mode-`120000` symlinks, `/root` `0700`, native `hostapd`/`iw`/`udhcpd`, `pixelado-core-bananads`, and `g_ether` all verified live with zero `/data/banana/mp/` bind-mounts.
- Direct USB-C to USB-C data cable (`OTG` → `DC/USB`) verified live at **~0.67 ms ping (0% loss)** with hitch-free Mario Kart DS gameplay.

### Verified `rgds-plus` USB Hardware Map

| Port Label | Color Convention | Controller / Driver | Role & Power |
|---|---|---|---|
| **`OTG`** | **Green** (Host) | `fd800000.usb` (`ehci-platform`) | Always-on USB 2.0 Host (`otg_switch` outputs **4.7V** continuously) |
| **`DC/USB`** | **Blue** (Guest) | `fcc00000.usb` (`dwc3-gadget`) | USB Device (`g_ether` gadget) |

> **Hardware Safety Warning:** **NEVER connect `OTG` → `OTG`** (Green → Green). Both `OTG` ports output 4.7V continuously via `otg_switch` and back-feeding VBUS between two hosts risks hardware damage. Always connect **Green (`OTG` / Host) → Blue (`DC/USB` / Guest)**.

---

## 3. Exact Changes Across All 3 Repos

### `BananaLinux` (branch `nds-multiplayer`)
**Track B — Buildroot / Kernel / DTS:**
- `buildroot/configs/banana_rgds_defconfig`
- `buildroot/configs/banana_rgds_plus_defconfig`
- `buildroot/configs/banana_universal_defconfig`
  - Enabled `BR2_PACKAGE_PIXELADO_CORE_BANANADS=y`, `BR2_PACKAGE_HOSTAPD=y`, `BR2_PACKAGE_HOSTAPD_DRIVER_NL80211=y`, `BR2_PACKAGE_IW=y`.
- `buildroot/Config.in`
  - Sourced external packages `pixelado-core-bananads` and `libenet`.
- `buildroot/board/rgds/busybox.fragment`
  - Enabled `CONFIG_UDHCPD=y`, `CONFIG_FEATURE_UDHCPD_WRITE_LEASES_EARLY=y`, `CONFIG_FEATURE_UDHCPD_BASE_IP_ON_MAC=y`.
- `buildroot/board/rgds/linux-banana-otg.fragment`
  - Enabled `CONFIG_USB_ETH=m`, `CONFIG_USB_CONFIGFS=y`, `CONFIG_USB_CONFIGFS_ECM=y`, `CONFIG_USB_F_ECM=m` (replacing `# CONFIG_USB_CONFIGFS is not set`).
- `buildroot/board/rgds/dts/rk3568-anbernic-rg-ds.dts`
- `buildroot/board/rgds/dts/rk3568-anbernic-rg-ds-plus.dts`
  - Added `phy-supply = <&otg_switch>;` inside `&usb2phy0_otg`.
- `buildroot/board/rgds/post-build.sh`
  - Added `if [ -f "$T/usr/libexec/banana/$s" ]; then chmod 0755 ...; fi` loop for `run-nds-mp`, `mp-hotspot`, `mp-usb` (passes `post-build-test.sh` and `shellcheck -s dash`).
- `buildroot/package/libretro-tic80/libretro-tic80.mk`
  - Added `-DCMAKE_C_FLAGS="$(TARGET_CFLAGS) -Wno-error=incompatible-pointer-types"` to fix an upstream GCC 14 build failure in `vendor/zip/src/zip.c:211` (`lstat` vs `struct stat64 *`).
- `buildroot/package/libenet/{Config.in,libenet.mk}` — static staging build of `lsalzman/enet` `v1.3.18` (`LIBENET_INSTALL_STAGING=YES`, `LIBENET_INSTALL_TARGET=NO`).
- `buildroot/package/pixelado-core-bananads/{Config.in,pixelado-core-bananads.mk}` — builds `SuperDrastic` + `melonDS` applying all 3 patch layers from `$(PIXELADO_CORES_DIR)/cores/nds/bananads/patches/` (`bananads/0001..0009` → upstream `melonds` → `melonds/0001..0015`) with `-DBANANADS_LAN=ON`, installing `/usr/bin/pixelado-core-bananads`.

**Track A — UI & Rootfs Scripts:**
- `ui/src/settings.h`, `ui/src/settings.cpp`, `ui/src/settings_mp.cpp`
- `system/rootfs/usr/libexec/banana/run-nds-mp`
- `system/rootfs/usr/libexec/banana/mp-hotspot`
- `system/rootfs/usr/libexec/banana/mp-usb`

### `pixelado-cores` (branch `main`)
- `cores/nds/bananads/patches/bananads/0009-Hardening-FF-lockout-menu-sync-and-wait-overlay.patch`
- `cores/nds/bananads/patches/melonds/0015-LAN-hardening-ENet-timeouts-host-hold-wait-and-host-gone.patch`

### Root `banana-multiplayer` (branch `master`)
- Docs: `MP_HARDENING_PLAN.md`, `TRACK_B_BRIEF.md`, `TRACK_B_HANDOFF.md`.
- Docker sync/build helpers: `scripts/sync-docker-work.sh`, `scripts/docker-build.ps1`.
- Updated submodule pointers for `BananaLinux` and `pixelado-cores`.

---

## 4. Fast Incremental Rebuilds (Cached Docker Buildroot Environment)

Everything from the full 55-minute Buildroot build is persisted on native Linux ext4 inside Docker:
- **Docker image:** `banana-buildroot:trixie` (Debian Trixie + all Buildroot host tools + `shellcheck` + `lz4` + non-root `builder` user).
- **Docker volume:** `banana-br-work` mounted at `/work`:
  - `/work/.buildroot` — Buildroot `2026.02.3`
  - `/work/dl` — all downloaded tarballs/git mirrors
  - `/work/ccache` — compiler cache
  - `/work/output/universal` — full built universal tree
  - `/work/src/BananaLinux` and `/work/src/pixelado-cores` — pure-LF Linux copies with POSIX permissions & real symlinks

### Critical Windows CRLF & Symlink Rule
Git on Windows (`core.autocrlf=true`, `core.symlinks=false`) checks out `BananaLinux/system/rootfs/*` scripts and `pixelado-cores` patches with **CRLF** and flattens Git mode-`120000` symlinks into plain text files (`system/rootfs/etc/asound.conf`, `etc/machine-id`, `root/.ssh`, `usr/lib/libtheoradec.so.1`). Never mount the Windows checkout directly as `BR2_EXTERNAL` or `BR2_ROOTFS_OVERLAY`—use `scripts/docker-build.ps1` (which runs `scripts/sync-docker-work.sh` inside `banana-buildroot:trixie`) to sync into `/work/src/...` with LF normalization, automatic mode-`120000` symlink + mode-`100755` executable restoration, and `unsquashfs` verification:
```powershell
.\scripts\docker-build.ps1 -Sync -Target universal -RestageDist
```

### Quick Package Rebuild Recipes (Minutes, Not Hours)
1. **After editing `banana-ui` (`ui/src/*`):**
   Sync into `/work/src/BananaLinux` (or run `sync-docker-work.sh --sync`), then run inside `banana-buildroot:trixie` as `builder`:
   ```sh
   make -C /work/src/BananaLinux BUILDROOT_DIR=/work/.buildroot OUT=/work/output PIXELADO_CORES_DIR=/work/src/pixelado-cores banana-ui-rebuild-universal universal
   ```
2. **After editing rootfs scripts (`run-nds-mp`, `mp-hotspot`, `mp-usb`):**
   Run `.\scripts\docker-build.ps1 -Sync -Target universal -RestageDist` (Buildroot re-syncs the overlay and regenerates `rootfs.squashfs` + image + `.update.tar` in ~25–60s).
3. **After editing kernel config or DTS (`linux-banana-otg.fragment`, `rk3568-anbernic-rg-ds*.dts`):**
   Sync into `/work/src/BananaLinux`, then run:
   ```sh
   make -C /work/src/BananaLinux BUILDROOT_DIR=/work/.buildroot OUT=/work/output PIXELADO_CORES_DIR=/work/src/pixelado-cores linux-reconfigure-universal universal
   ```
4. **After editing `pixelado-cores` patches:**
   Sync into `/work/src/pixelado-cores`, then run:
   ```sh
   make -C /work/src/BananaLinux BUILDROOT_DIR=/work/.buildroot OUT=/work/output PIXELADO_CORES_DIR=/work/src/pixelado-cores pixelado-core-bananads-dirclean-universal universal
   ```

---

## 5. Next Up

### Phase 1 — Foolproof Auto-USB + Track C Waiting Modal
- **`mp-usb auto-up`:**
  - Eliminate manual Host/Guest selection by auto-detecting cable role from the plugged port.
  - Never flip `fcc00000.usb` (`DC/USB`) to host mode when using the dedicated `OTG` (`fd800000.usb`) host port.
  - Fix local `usb0` (`g_ether` gadget) vs peer `cdc_ether` interface detection so both sides converge cleanly regardless of plug-in order.
- **Track C Waiting Modal in `banana-ui`:**
  - Show a modal connecting/waiting overlay with a spinner, status text, **Hold-B to cancel**, and face-button mash lockout while `mp-usb` / `mp-hotspot` establishes the link.

### Phase 2 — Wireless Car Hotspot Tuning & Kid-Proof Flow
- **Diagnose & fix wireless Car Hotspot hitching:**
  - Verify/enforce `iw dev wlan0 set power_save off` on both Host and Guest.
  - Tune `hostapd` WMM / DTIM / beacon parameters for low-jitter DS LAN frames.
  - Suppress background `wpa_supplicant` / UI Wi-Fi scans while an active Car Hotspot session is running.
- **Simpler kid-proof wireless flow:** Streamline Car Hotspot Host/Join UX to match the zero-friction auto-USB experience.
