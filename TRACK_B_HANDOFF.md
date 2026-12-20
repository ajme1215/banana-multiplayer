# Track B Handoff — DS Multiplayer (`rgds-plus`)

> **Build:** `banana-universal-0.7.0` (Phase 1 USB-C & Phase 2 5 GHz Car Hotspot hardware-verified on `.56` / `.63`; Phase 3 Kid-Proof 2-Press DS Multiplayer — `mp-hotspot auto` + top-level `Wireless` / `Wired` in the DS `X` menu — implemented with TDD, incrementally repacked & verified; ready for `.56` / `.63` live test).

## 1. Current Artifacts (`dist/`, gitignored)

| Artifact | Size | SHA-256 |
|---|---|---|
| `dist/banana-universal-0.7.0.update.tar` | 208,588,800 B | `8B2F5F63E7D6ED4B4073BD9DEA597C0A8F35EDADCE943CD6D84F53989507DD7F` |
| `dist/banana-universal.img.gz` | 207,449,731 B | `DD7333045693F6361D2771E70D712B153A56D89E87371E8B1EE034A9D09B25AC` |

- **Squashfs (`unsquashfs -ll`):** PASS — all 4 symlinks `lrwxrwxrwx` (`etc/asound.conf`, `etc/machine-id`, `root/.ssh`, `usr/lib/libtheoradec.so.1`), `/root` `drwx------`, `mp-usb` / `mp-hotspot` / `run-nds-mp` / `wifi` / `10-wifi` `-rwxr-xr-x`, pure LF (`CR=0`), `sh -n` clean.
- **Unit tests:**
  - `scripts/test-mp-usb.sh`: **4/4 PASS** (`sh` and `sh --posix`) covering `find_host_peer_if()`, `set_usb_role()` skip-on-match, `load_gadget()` `ep0out` retry, and `auto-up` cancel (`exit 130`).
  - `scripts/test-mp-hotspot.sh`: **15/15 PASS** (`sh` and `sh --posix`) covering Phase 2 (Tests 1–10: 5 GHz primary config + no premature IP before `AP-ENABLED`, 2.4 GHz fallback, `chan_to_freq()` + dual-band `scan_freq`, `find_bin()` precedence, `cancel` exit `130`, idempotent `down` + `MP_HOTSPOT_NO_RESTORE=1`, failure/cancel/`SIGTERM` traps, `join-up` logging, `wifi` lock-safe teardown, `sleep.d/10-wifi pre`) and Phase 3 (Tests 11–15: `auto` immediate join without `hostapd`/duplicate `wifi down`, `auto` absent -> 5 GHz Ch 149 & 2.4 GHz Ch 6 host, mid-stagger discovery join, deterministic MAC last-byte stagger `1..4`, and `cancel` during scan/stagger exiting `130` with home Wi-Fi restore).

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
- **Phase 2 hardware verification (`1A48FCB8...`):** PASS on `.56` and `.63` — 5 GHz Car Hotspot Host/Join, Wi-Fi auto-recovery, and teardown verified on both handhelds.

---

## 5. Phase 3 Status (Kid-Proof 2-Press DS Multiplayer — Ready for Hardware Test)

- **Implemented & committed on `nds-multiplayer` (`5ce06b64`, `159a07e7`):**
  1. `BananaLinux/system/rootfs/usr/libexec/banana/mp-hotspot`:
     - Added `auto [timeout_s]` subcommand (default 60 s) while keeping `available`, `host-up`, `join-up`, `down`, `cancel`, and `status` unchanged; extracted shared `build_scan_freqs()`, `do_host_ap()`, and `do_join_ap()` helpers so `auto` stops normal Wi-Fi once and never redundantly calls `wifi down`.
     - Scan-first (`PROGRESS:Looking for another handheld...`, `iw dev wlan0 scan freq 5745 2437`, exact SSID match via `awk` `ENVIRON`) with deterministic MAC-derived anti-collision stagger (`mac_stagger_scans()`: `1..4` extra scans from `/sys/class/net/wlan0/address` last byte, spaced ~0.8 s via 4×0.2 s `$CANCEL_FILE` polls).
     - Joins immediately if `BananaDS-MP` is found on initial scan or during stagger (`stdout: join 10.42.0.1`); otherwise emits `PROGRESS:Starting wireless room...`, starts 5 GHz Ch 149 AP (with 2.4 GHz Ch 6 fallback + `udhcpd`), and prints `host 10.42.0.1`.
     - Supports `mp-hotspot cancel` cleanly across every phase (`exit 130` + home Wi-Fi restore).
  2. `BananaLinux/ui/src/{settings.h,settings.cpp,settings_mp.cpp}`:
     - DS per-game `X` ("This game") menu now puts **Wireless** (`Play (Auto)`) at row 0 and **Wired** (`Play (Auto)`) at row 1 (even when a game guide exists), keeps per-game emulator/shader/3D rows directly below, and moves the full legacy menu to **Advanced Multiplayer** at the bottom.
     - Selecting **Wireless** launches `mp-hotspot auto 60` inside the kid-proof `MpWait` modal (`MODE_HOTSPOT_AUTO`: button-mash/touch lockout, live `PROGRESS:` streaming, 1 s Hold-B cancel calling `mp-hotspot cancel`, and instant-rematch fast path when `mp-hotspot status` already shows active `host`/`join`), parses `host` vs `join`, and launches `run-nds-mp` automatically.
     - Selecting **Wired** launches the existing auto-role `mp-usb` waiting modal directly (zero submenu).
     - Routed active `mpWaiting()` before page dispatch in `press`/`release`/`touch`/`renderPage`/`update`/`pageWake` so cancel/error returns cleanly to `This game` (`X` menu) with error text shown in the top-screen card; fixed pre-existing `helpCheck()` `PG[]` array bounds.
     - Hidden Download Play rows (`MP_USB_DLP`, `MP_HOST_DLP`, `MP_JOIN_DLP`) in **Advanced Multiplayer** whenever DS BIOS files are missing (`!mpBiosMissing.empty()`).
  3. `scripts/test-mp-hotspot.sh`: expanded to **15/15 PASS** (`sh` and `sh --posix`).
- **Pending hardware check:** Flash `dist/banana-universal-0.7.0.update.tar` (`8B2F5F63...`) onto `.56` and `.63` and verify:
  - 2-press **Wireless** (`X` -> `A`) sequential and simultaneous presses on both handhelds (confirming 5 GHz auto-role negotiation and measuring `iw scan` + `AP-ENABLED` latency in `/data/banana/logs/mp-hotspot.log` to confirm stagger prevents dual-host collisions).
  - 2-press **Wired** (`X` -> `Down` -> `A`) with `OTG -> DC/USB`.
  - 1 s Hold-B cancel during Wireless scan/stagger/host/join restoring home Wi-Fi and returning cleanly to `This game`.
  - **Advanced Multiplayer** at the bottom of `X` hiding Download Play rows when `/data/bios` lacks BIOS files.
