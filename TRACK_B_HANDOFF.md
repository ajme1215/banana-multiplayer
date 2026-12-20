# Track B Handoff — DS Multiplayer (`rgds-plus`)

> **Build:** `banana-universal-0.7.0` (Phase 1 complete, packed & verified; ready for `.56` / `.63` live test and Phase 2 Car Hotspot implementation).

## 1. Current Artifacts (`dist/`, gitignored)

| Artifact | Size | SHA-256 |
|---|---|---|
| `dist/banana-universal-0.7.0.update.tar` | 208,568,320 B | `E3933FD39CFFF9C7325513EEE051E0CD5C0893D766F3049E5B1B4DFF709EDFA0` |
| `dist/banana-universal.img.gz` | 207,435,364 B | `1574A807059FB5025E6B584E8CB6C9CF03D58BAC6F5956748A6A0BC7E51D42D9` |

- **Squashfs (`unsquashfs -ll`):** PASS — all 4 symlinks `lrwxrwxrwx` (`etc/asound.conf`, `etc/machine-id`, `root/.ssh`, `usr/lib/libtheoradec.so.1`), `/root` `drwx------`, `mp-usb` / `mp-hotspot` / `run-nds-mp` `-rwxr-xr-x`, pure LF, `sh -n` clean.
- **Unit tests (`scripts/test-mp-usb.sh`):** **4/4 PASS** (`sh` and `sh --posix`) covering `find_host_peer_if()`, `set_usb_role()` skip-on-match, `load_gadget()` `ep0out` retry, and `auto-up` cancel (`exit 130`).

---

## 2. Verified Hardware & Buildroot Facts (`rgds-plus`)

- **USB port map:**
  - `OTG` (**Green**, Host) = `fd800000.usb` (`ehci-platform`, always-on USB 2.0 Host, 5V VBUS).
  - `DC/USB` (**Blue**, Guest/Charge) = `fcc00000.usb` (`dwc3-gadget`, `g_ether` Device).
  - Never connect `OTG -> OTG`. Direct C-to-C `OTG -> DC/USB` verified at ~0.67 ms ping, 0% loss.
- **Hot-plug charging fix:** Removed `phy-supply = <&otg_switch>;` from `&usb2phy0_otg` in `BananaLinux/buildroot/board/rgds/dts/rk3568-anbernic-rg-ds{,-plus}.dts` (restores 0V idle VBUS & hot-plug charging while keeping `OTG` 5V intact; verified via `dtc` on extracted update-tar DTBs).
- **Docker / Buildroot (`banana-buildroot:trixie`, volume `banana-br-work` at `/work`):**
  - `scripts/sync-docker-work.sh` LF-normalization bug fixed (`grep -rlIZ` + `file --mime-encoding`); run `.\scripts\docker-build.ps1 -Sync -SkipBuild` in `pwsh` before incremental builds.
  - **DTS rebuild gotcha:** `BANANA_LINUX_RGDS_DRIVERS` (`buildroot/external.mk`) copies `dts/*.dts` and applies `dts-patches/*.patch` during `LINUX_POST_PATCH_HOOKS`, so DTB-only rebuilds must refresh `/work/output/universal/build/linux-custom/arch/arm64/boot/dts/rockchip/` + apply `dts-patches/*.patch` before running `linux-rebuild-universal universal`.
  - **Incremental UI/script rebuild:** `make -C /work/src/BananaLinux BUILDROOT_DIR=/work/.buildroot OUT=/work/output PIXELADO_CORES_DIR=/work/src/pixelado-cores banana-ui-rebuild-universal universal`.
  - **Isolation rule:** Never let subagents touch Docker, `banana-br-work`, or `scripts/docker-build.ps1`.

---

## 3. Phase 1 Status (Complete — Pending Live Two-Way Check)

- **Implemented:**
  - `BananaLinux/system/rootfs/usr/libexec/banana/mp-usb`: split `find_host_peer_if()` (`cdc_ether`/`cdc_ncm`/`rndis_host`) vs `find_gadget_if()`; `auto-up [timeout]` + `cancel` (`exit 130`); `host-up` preserves `fcc00000.usb` for charging; `set_usb_role()` skips write if already matching (fixes DWC3 `failed to enable ep0out` race) + `sleep 0.5` only on change; `unload_gadget()` `sleep 0.25`; `load_gadget()` `dmesg` `ep0out` count check + up to 2 retries.
  - `BananaLinux/system/rootfs/usr/libexec/banana/run-nds-mp`: `EXIT`/`INT`/`TERM`/`HUP` trap runs `mp-usb down`; prefers `/usr/bin/pixelado-core-bananads` and `/usr/libexec/banana/mp-usb` over `/data/banana/mp/`.
  - `BananaLinux/ui/src/{settings_mp.cpp,settings.h,settings.cpp,main.cpp}`: single-button **USB Cable** launch, detached async `mp-usb auto-up 60`, dual-screen waiting modal (spinner, 6 s cable hint, role-detected launch banner, strict button/touch mash lockout, 1 s continuous Hold-B cancel), and `/usr/libexec/banana/` priority over `/data/banana/mp/`.
- **Pending hardware check:** Flash `dist/banana-universal-0.7.0.update.tar` onto `.56` and `.63` and verify two-way `OTG <-> DC/USB` connection.

---

## 4. Phase 2 Ready-to-Execute Plan (5 GHz Car Hotspot + Async Modal)

- **Verified live on `.56` (no Buildroot config, kernel, or modprobe edits needed):**
  - `rtw88_8821cs` already boots with `rtw88_core` `disable_lps_deep=Y` (`/etc/modprobe.d/rtw88.conf` already present).
  - `BR2_PACKAGE_WIRELESS_REGDB=y` already enabled, `/lib/firmware/regulatory.db` present, `iw reg get` = `country US: DFS-FCC`.
  - 5 GHz non-DFS ch 36–48 (23 dBm) & ch 149–165 (30 dBm) unlocked with no `(no IR)`, HT20/40 + VHT supported.
- **Exact files to edit next:**
  1. `BananaLinux/system/rootfs/usr/libexec/banana/mp-hotspot`:
     - Prefer `/usr/sbin` before `/data/banana/mp/bin` in `find_bin()`.
     - Default 5 GHz AP (`hw_mode=a`, `country_code=US`, `channel=149` [5745 MHz] or `36` [5180 MHz], `ieee80211d=1`, `ieee80211n=1`, `ieee80211ac=1`, `vht_oper_chwidth=0`, `wmm_enabled=1`, `uapsd_advertisement_enabled=0`, `beacon_int=100`, `dtim_period=1`, `disassoc_low_ack=0`, `ap_max_inactivity=300`) with automatic fallback to 2.4 GHz ch 6 (`2437 MHz`).
     - Fix `Failed to set beacon parameters` / `INTERFACE-DISABLED`: remove premature `ip link set wlan0 up` + `ip addr add` before `hostapd` (keep `wlan0` down/flushed until `AP-ENABLED`); moving to 5 GHz `hw_mode=a` also avoids 2.4 GHz ERP/HT-protection beacon churn on STA disconnect.
     - Fix `join-up` frequency list: replace `2407 + AP_CHAN * 5` with dual-band `scan_freq=5745 2437` (or `5180 2437`), add `country=US`, `disable_scan_offload=1`, `bgscan=""`, enforce `iw dev wlan0 set power_save off` pre/post assoc, add `cancel` + configurable timeout + `PROGRESS:` stderr lines.
  2. `BananaLinux/ui/src/{settings.h,settings_mp.cpp}`:
     - Generalize `MpUsbWait` -> `MpWait` (`MODE_USB`, `MODE_HOTSPOT_HOST`, `MODE_HOTSPOT_JOIN`), replace synchronous `popen()` in `launchHost`/`launchJoin` with async waiting modal + `PROGRESS:` status updates + 1 s Hold-B cancel + mash lockout + instant-rematch fast path.
  3. *(Optional)* `BananaLinux/system/rootfs/etc/banana/sleep.d/10-wifi`: stop active `mp-hotspot` daemons in `pre` before unloading `rtw88_8821cs`.
