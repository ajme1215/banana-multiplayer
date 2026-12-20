# Track B Handoff — DS Multiplayer (`rgds-plus`)

> **Build:** `banana-universal-0.7.0` (Phase 1 verified on both handhelds; Phase 2 5 GHz Car Hotspot + Wi-Fi lockup / silent-join fixes implemented with TDD, incrementally repacked & verified; ready for `.56` / `.63` live Car Hotspot re-test).

## 1. Current Artifacts (`dist/`, gitignored)

| Artifact | Size | SHA-256 |
|---|---|---|
| `dist/banana-universal-0.7.0.update.tar` | 208,578,560 B | `1A48FCB8DCB5AF40ED2B5EA48460398E1C790D7E2C8889E59944A80E15E028FF` |
| `dist/banana-universal.img.gz` | 207,443,852 B | `592DA424A25C2AEB65C875DDB63B5C196BC14E71812014975C859735F85D4C61` |

- **Squashfs (`unsquashfs -ll`):** PASS — all 4 symlinks `lrwxrwxrwx` (`etc/asound.conf`, `etc/machine-id`, `root/.ssh`, `usr/lib/libtheoradec.so.1`), `/root` `drwx------`, `mp-usb` / `mp-hotspot` / `run-nds-mp` / `wifi` / `10-wifi` `-rwxr-xr-x`, pure LF (`CR=0`), `sh -n` clean.
- **Unit tests:**
  - `scripts/test-mp-usb.sh`: **4/4 PASS** (`sh` and `sh --posix`) covering `find_host_peer_if()`, `set_usb_role()` skip-on-match, `load_gadget()` `ep0out` retry, and `auto-up` cancel (`exit 130`).
  - `scripts/test-mp-hotspot.sh`: **10/10 PASS** (`sh` and `sh --posix`) covering 5 GHz primary config + no premature IP before `AP-ENABLED`, automatic 2.4 GHz fallback, `chan_to_freq()` + dual-band `scan_freq`, `find_bin()` precedence, `cancel` (`exit 130`), idempotent `down` restoring `managed` mode + home Wi-Fi (`MP_HOTSPOT_NO_RESTORE=1`), failure/cancel/`SIGTERM` traps auto-restoring home Wi-Fi, `join-up` entry/failure logging, `wifi` stopping active/stray/in-flight hotspot before `wpa_supplicant` without holding `wifi.lock`, and `sleep.d/10-wifi pre` handling in-flight `was_wifi` + stray `hostapd`.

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

## 3. Phase 1 Status (Verified on Both Handhelds)

- **Implemented & committed on `nds-multiplayer`:**
  - `BananaLinux/system/rootfs/usr/libexec/banana/mp-usb`: split `find_host_peer_if()` (`cdc_ether`/`cdc_ncm`/`rndis_host`) vs `find_gadget_if()`; `auto-up [timeout]` + `cancel` (`exit 130`); `host-up` preserves `fcc00000.usb` for charging; `set_usb_role()` skips write if already matching (fixes DWC3 `failed to enable ep0out` race) + `sleep 0.5` only on change; `unload_gadget()` `sleep 0.25`; `load_gadget()` `dmesg` `ep0out` count check + up to 2 retries.
  - `BananaLinux/system/rootfs/usr/libexec/banana/run-nds-mp`: `EXIT`/`INT`/`TERM`/`HUP` trap runs `mp-usb down`; prefers `/usr/bin/pixelado-core-bananads` and `/usr/libexec/banana/mp-usb` over `/data/banana/mp/`.
  - `BananaLinux/ui/src/{settings_mp.cpp,settings.h,settings.cpp,main.cpp}`: single-button **USB Cable** launch, detached async `mp-usb auto-up 60`, dual-screen waiting modal (spinner, 6 s cable hint, role-detected launch banner, strict button/touch mash lockout, 1 s continuous Hold-B cancel), and `/usr/libexec/banana/` priority over `/data/banana/mp/`.
- **Hardware check:** PASS on `.56` and `.63` — two-way `OTG <-> DC/USB` connection verified and `ep0out` self-recovery confirmed in `dmesg`.

---

## 4. Phase 2 Status (Complete — Pending Live Car Hotspot Check)

- **Verified live on `.56` (no Buildroot config, kernel, or modprobe edits needed):**
  - `rtw88_8821cs` already boots with `rtw88_core` `disable_lps_deep=Y` (`/etc/modprobe.d/rtw88.conf` already present).
  - `BR2_PACKAGE_WIRELESS_REGDB=y` already enabled, `/lib/firmware/regulatory.db` present, `iw reg get` = `country US: DFS-FCC`.
  - 5 GHz non-DFS ch 36–48 (23 dBm) & ch 149–165 (30 dBm) unlocked with no `(no IR)`, HT20/40 + VHT supported.
- **Implemented:**
  1. `BananaLinux/system/rootfs/usr/libexec/banana/mp-hotspot`:
     - System binaries (`/usr/sbin`, `/sbin`, `/usr/bin`, `/bin`) preferred before `/data/banana/mp/bin` in `find_bin()`.
     - Fixed `Failed to set beacon parameters` / `INTERFACE-DISABLED` race: keeps `wlan0` down & flushed until `AP-ENABLED`, then assigns `10.42.0.1/24`, broadcast route, and `iw dev wlan0 set power_save off`.
     - Defaults to 5 GHz AP (`country_code=US`, `hw_mode=a`, `channel=149` [5745 MHz, overridable via `MP_HOTSPOT_CHAN_5G`], `ieee80211d=1`, `ieee80211n=1`, `ieee80211ac=1`, `vht_oper_chwidth=0`, `wmm_enabled=1`, `uapsd_advertisement_enabled=0`, `beacon_int=100`, `dtim_period=1`, `disassoc_low_ack=0`, `ap_max_inactivity=300`, `max_num_sta=8`) with automatic ~4 s fallback to 2.4 GHz (`hw_mode=g`, `channel=6`, `ieee80211n=1`, no VHT); persists `band=5g|2g` and `channel=<ch>` in state.
     - Fixed `join-up [timeout_s]` (default 60 s) with `chan_to_freq()` + dual-band `scan_freq=5745 2437`, `country=US`, `ap_scan=1`, `disable_scan_offload=1`, `bgscan=""`, pre/post `iw dev wlan0 set power_save off`, `cancel` (`/run/banana/mp-hotspot/cancel` + `op.pid`, `exit 130`), `MP_HOTSPOT_NO_RESTORE=1` support, and `PROGRESS:` stderr updates.
  2. `BananaLinux/system/rootfs/usr/libexec/banana/wifi`: detects active `mp-hotspot` state, running `hostapd`, or `wlan0` in `type AP` (`hotspot_active()`), and cleanly tears it down (`MP_HOTSPOT_NO_RESTORE=1 /usr/libexec/banana/mp-hotspot down 9>&-` + fallback `killall hostapd` + `wlan0` down/flush/`set type managed`) before acquiring `wifi.lock` (and unlocking/relocking on race) on `up`/`restart`/`scan` so `wpa_supplicant` can never collide with `hostapd` and segfault; pure LF.
  3. `BananaLinux/system/rootfs/etc/banana/sleep.d/10-wifi`: stops active `mp-hotspot` daemons (and stray `hostapd`) in `pre` (`MP_HOTSPOT_NO_RESTORE=1`) and preserves `wifi-was-up` from both `state` (`was_wifi=1`) and early `was_wifi` (`1`) before `modprobe -r rtw88_8821cs`; pure LF.
  4. `BananaLinux/system/rootfs/usr/libexec/banana/run-nds-mp`: extended `EXIT`/`INT`/`TERM`/`HUP` trap (`cleanup_mp_links`) to also run `mp-hotspot down` whenever `/run/banana/mp-hotspot` exists or `hostapd` is running (never disrupting normal Wi-Fi LAN games).
  5. `BananaLinux/ui/src/{settings.h,settings_mp.cpp}`: generalized `MpUsbWait` -> `MpWait` (`MODE_USB`, `MODE_HOTSPOT_HOST`, `MODE_HOTSPOT_JOIN`), added stderr line callback to `spawnAndCapture()` for live `PROGRESS:` updates, async-signal-safe post-`fork` exec error reporting, timestamped diagnostic logging to `/data/banana/logs/mp-hotspot.log`, reliable `mp-hotspot down` on `Back` (key + touch), `START`, `MP_STOP_LINK`, `~MpWait()` abort, Hold-B cancel race, and launch-handoff failure, and live-IP fast-path guard for `join-up`. Verified zero UI regression hiding `storeapps` / Apps shelf (`library.cpp`, `playtime.h`, and `systems.conf` untouched vs upstream `4323ca9d`).
  6. `scripts/test-mp-hotspot.sh`: 10/10 POSIX mock tests passing (`sh` and `sh --posix`).
- **Hardware test results (`CEFB7669...` -> fixed in `1A48FCB8...`):**
  - Confirmed 5 GHz Ch 149 AP (`band=5g chan=149`, `10.42.0.1`) came up cleanly on `.63` with zero beacon errors.
  - Fixed Bug 1 (Wi-Fi lockup / `wpa_supplicant` segfault against `hostapd`): added immediate logging + `EXIT`/`INT`/`TERM`/`HUP` rollback traps + idempotent `down` (`down -> flush -> iw dev wlan0 set type managed -> up` + Wi-Fi restore) + `stop_active_op()` in `mp-hotspot`, `clear_hotspot()` lock-safe guard in `wifi`, game-exit teardown in `run-nds-mp`, and exit/cancel/back teardown in `settings_mp.cpp`.
  - Fixed Bug 2 (silent join failure on `.56`): immediate entry + failure logging in `mp-hotspot` (`host-up`, `join-up`, `down`, `cancel`), `find_bin` resolution + pre-up `managed` reset in `join-up`, live IP requirement in `status`, and diagnostic logging + error surfacing in `settings_mp.cpp`.
- **Pending hardware re-test:** Flash `dist/banana-universal-0.7.0.update.tar` (`1A48FCB8...`) onto `.56` and `.63` and verify 5 GHz Car Hotspot Host/Join (Multi-Card + DLP), game-exit & Back/Hold-B Wi-Fi auto-recovery, and lid sleep/wake recovery.
