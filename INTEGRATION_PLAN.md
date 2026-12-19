# Integration Plan: `pixelado-core-bananads` into Native BananaOS (`BananaLinux`)

> **Status:** Phase 1 Read-Only Audit Complete — **Awaiting Approval before Phase 2 Implementation.**
> Zero source files in `pixelado-cores/` or `BananaLinux/` have been modified.

---

## Executive Summary

Integrating `pixelado-core-bananads` directly into BananaOS's native launcher (`banana-ui`) is **fully viable without Pixelado Party** and requires **zero core patches for TF2 ROM paths**:

- `pixelado-core-bananads` is a **standalone `aarch64` BananaDS (melonDS) executable**, not a libretro core.
- Pixelado Party's sockets (`party.fd` / `PIXELADO_PARTY_FD`, `room.ctl`, `wifi.lobbyctl_dir`) are **100% optional**; when omitted, the core runs standalone with BananaDS's built-in KMS in-game menu and direct ENet LAN multiplayer over UDP.
- `pixelado-core-bananads` has **no hardcoded `/data/roms/` or `/mnt/` assumptions** — it accepts any ROM path (including BananaOS TF2 paths under `/run/sd2/roms/nds/...`) and automatically falls back from `mmap` to reading into RAM for removable SD cards.
- `BananaLinux` already scans TF1 (`/data/roms/nds`) and TF2 (`/run/sd2/roms/nds`), stores the exact absolute path in `Game::path`, generates unique per-card DS MAC addresses via `/data/banana/machine-id` → `/etc/machine-id`, and has a full DRM/KMS/ALSA/evdev/`bananad` launch pipeline in `ui/src/main.cpp` (`runGame`) plus built-in Wi-Fi IP lookup (`Settings::refreshInfo`), on-screen keyboard (`Page::KEYBOARD`), and modal dialogs (`Settings::askButtons`).
- Stock single-player DS launching (`/usr/libexec/banana/run-nds`, `/usr/libexec/banana/run-bananads`, `/usr/libexec/banana/run-drastic`, `/usr/bin/bananads`) remains **100% untouched**.

---

## 1. Audit of `pixelado-cores` (`pixelado-core-bananads`)

### 1.1 Architecture & Packaging
- **Output binary:** Standalone `aarch64` ELF binary `pixelado-core-bananads` (built from CMake target `bananads`, stripped to `cores/nds/bananads/dist/pixelado-core-bananads`).
  - Note: `common/` (`partyctl.c`, `roomctl.c`, `line.c`) and `retro/` are **not** linked by `pixelado-core-bananads` (`common/README.md:14-18`); they belong to the libretro-based GBA/SNES cores.
- **Pinned upstreams (`cores/nds/bananads/upstream.lock`):**
  - SuperDrastic (`bananads/`): `https://github.com/JorreFog/SuperDrastic.git` @ `e54aaa8e2693352ad9f33a0d3d75ea4b887f1957`
  - melonDS: `https://github.com/melonDS-emu/melonDS` @ `906e9ebb27da8c6a715cd7abab4abfe8a8d29427`
  - Patched in order by `cores/nds/bananads/build/release-build.sh:106-113`:
    1. `cores/nds/bananads/patches/bananads/0001`–`0008`
    2. Upstream `bananads/patches/melonds/*.patch`
    3. `cores/nds/bananads/patches/melonds/0001`–`0014`
- **Manifest (`cores/nds/bananads/manifest`):** `version=0.1.0`, `bananaos=0.5.3.4`, `binary_sha=fb8b567375da74cccf6fc8dc51fb2d2b48e4b6db3c8eceaa526a2de13fdc8306`.

### 1.2 Exact Entry Point, CLI, Config File, and Environment Variables
- **Entry point:** `int main(int argc, char** argv)` in `bananads/src/main.cpp` (`patches/bananads/0001:3178-3295`, `0005:209-248`).
- **Exact CLI syntax (`patches/bananads/0001:3196`):**
  ```
  pixelado-core-bananads [--config file] [--set key=value]... [--frontend kms|sdl|headless] <game.nds|@firmware>
  ```
- **Config file & override precedence:**
  - Default config file: `${BANANADS_DATA:-/data/bananads}/bananads.conf` (`0001:1069-1070`, `0002:314-315`).
  - Every config key maps to an environment variable `BANANADS_<KEY>` (dots → underscores, uppercase). **Environment variables win over `bananads.conf`** (`0001:66,302,3223`).
- **ROM Path & Boot Mode:**
  - Positional arg `<rom>` (any absolute or relative path) or `@firmware` (`0001:1568,3210-3214`).
  - `boot` / `BANANADS_BOOT`: `game` (default) or `firmware` (if `BANANADS_BOOT=firmware` and no positional arg, `rom` defaults to `"@firmware"`, `0001:3212`).
  - `resume.on_start` / `BANANADS_RESUME_ON_START`, `resume.on_quit` / `BANANADS_RESUME_ON_QUIT`: automatically forced `"off"` for `@firmware`/`boot=firmware` (`0001:3222-3225`), but **default to `on` for normal ROM launches** — our multiplayer wrapper must explicitly export both as `off`.
- **TF1 / TF2 (`sd2`) Path Safety Verification:**
  - `Emu::load_rom(const std::string& path)` (`0001:1559-1660`) opens whatever path is passed.
  - **Zero hardcoded `/data/roms/` or `/mnt/` paths exist anywhere in `pixelado-cores`.**
  - `rom.map` (`true` by default) tries `mmap` when `mappable(path)` and cleanly falls back to reading the ROM via `std::ifstream` into a heap buffer for removable cards (`0001:1578-1589`).
  - Saves go to `BANANADS_SAVE_DIR` (if unset, beside the ROM).
  - **Non-ROM hardcoded defaults to be aware of:**
    - `bananads/src/emu.cpp` (`0001:1069-1070`) & `frontend_kms.cpp` (`0002:314-315`): writes runtime `wifi.local = ...` mutations into `${BANANADS_DATA:-/data/bananads}/bananads.conf` (e.g., host disconnect writes `wifi.local = off`). Because `BANANADS_WIFI_LOCAL` in the environment always overrides `bananads.conf` on every launch, setting env vars cleanly isolates each session (and stock `/usr/bin/bananads` is built with `-DBANANADS_LAN=OFF` and ignores `wifi.local`).
    - `pixelado-core-bananads` does **not** natively open `.zip`/`.7z` archives; BananaOS's `/usr/libexec/banana/nds-unpack` must unpack them first (just like stock `run-bananads:198-202`).

### 1.3 Multiplayer Modes, Ports, and Protocol (Direct LAN — No Daemon Needed)
- **Transport:** melonDS ENet (UDP) LAN stack (`libenet.a` statically linked). **No Pixelado Party daemon, lobby server, or IPC socket is needed.**
- **Hardcoded UDP Ports (not configurable via CLI/env):**
  | Port | Protocol | Purpose | Source |
  |---|---|---|---|
  | `7063` | UDP broadcast (`255.255.255.255`) | Host discovery beacons (1/s, `BDS` tag + 4-byte gamecode + flags) | `melonds/0002:27-31`, `melonds/0013:49`, `bananads/0001:48` |
  | `7064` | UDP (ENet, DSCP 46 EF, throttle off) | Active multiplayer session & in-band room pause (`Cmd_Hold`/`Cmd_HoldState`) | `bananads/0001:48,725`, `melonds/0003:81-91,244-251`, `melonds/0013:45-47` |
  | `7065` | UDP (`BPE?` / `BPE!`) | Real RTT latency echo (1/s) | `bananads/0002:96-171` |
- **Mode & Peer Parameters (`Emu::setup_local()`, `0001:432-486`, `0005:27-43`):**
  - `wifi.local` / `BANANADS_WIFI_LOCAL`:
    - `host` — starts ENet host immediately on UDP `7064` and broadcasts on UDP `7063`.
    - `join:<ipv4>` — connects directly to `<ipv4>:7064` (5 s connect timeout).
    - `join` — listens on UDP `7063` for hosts (selectable in BananaDS's in-game menu → Quick settings → Local multiplayer).
    - `auto` — waits for game Wi-Fi, listens 2–3 s, joins matching-gamecode host or hosts.
    - `autojoin` — listens and joins without ever hosting (useful for `@firmware` Download Play clients when no IP is specified).
    - `off` — disables LAN.
  - `wifi.local_players` / `BANANADS_WIFI_LOCAL_PLAYERS`: `2`–`16` (default `4`).
  - `wifi.local_join_retry_s` / `BANANADS_WIFI_LOCAL_JOIN_RETRY_S`: `0`–`120` (default `0`). **Set to `30`** on `join:<ipv4>` clients so if the guest launches slightly before the host starts listening, it automatically retries every 3 s upon seeing the host's UDP `7063` beacon (`0002:228-246`, `0005:33-41`).
  - `firmware.nickname` / `BANANADS_FIRMWARE_NICKNAME`: player name (UTF-8 → UCS-2, max 10 chars; used both in DS firmware and ENet host/client name).
  - `firmware.profile` / `BANANADS_FIRMWARE_PROFILE`: `on` injects `firmware.nickname`/`color`/`language` into both user-data slots of the user firmware working copy when booting `@firmware` (`0005:108-149`).
  - `BANANADS_WIFI_LAZY=1`: optional melonDS optimization (`melonds/0012:68-70`) that folds idle Wi-Fi USTimer ticks and improves multiplayer FPS (off by default, explicitly enabled by Pixelado Party).
  - **MAC uniqueness:** `wifi_mac()` (`0001:1697-1700`) generates `00:09:BF` + 3-byte FNV-1a of `/etc/machine-id` into both generated and user firmware. BananaOS already populates a unique per-card `/etc/machine-id` → `/run/banana/machine-id` from `/data/banana/machine-id` (`system/rootfs/etc/init.d/rcS:107-122`).
- **Multi-Card vs. DS Download Play (DLP) Matrix:**
  | Scenario | ROM Argument | `BANANADS_BOOT` | `BANANADS_WIFI_LOCAL` | Real BIOS/Firmware Required? |
  |---|---|---|---|---|
  | **Host Multi-Card** | `<rom.nds>` | *(unset / `game`)* | `host` | No (uses FreeBIOS + generated firmware) |
  | **Join Multi-Card** | `<rom.nds>` | *(unset / `game`)* | `join:<host_ip>` (+ `retry_s=30`) | No (uses FreeBIOS + generated firmware) |
  | **Host Download Play** | `<rom.nds>` | *(unset / `game`)* | `host` | **Core does NOT load user BIOS/firmware on Host** (`firmware_boot_ == false`); user chooses Single-Card / Download Play inside the game. *(See Section 4 Decision Point #1.)* |
  | **Join Download Play** | `@firmware` | `firmware` | `join:<host_ip>` (+ `retry_s=30`) or `autojoin` | **YES — strictly required** (`bios9.bin`, `bios7.bin`, `firmware.bin` in `/data/bios`). Boots real DS Home Menu with empty cart slot so guest taps **DS Download Play**. |

### 1.4 BIOS / Firmware Resolution (`load_user_firmware()`, `0001:1463-1503`)
- **Default directory:** `/data/bios`, overridable via `--set bios=<dir>` or `BANANADS_BIOS=<dir>` (`0001:268`). Individual files can also be overridden with `bios9`, `bios7`, `firmware` (`BANANADS_BIOS9`, `BANANADS_BIOS7`, `BANANADS_FIRMWARE`).
- **Exact files & validation rules checked by `load_user_firmware()`:**
  1. **ARM9 BIOS** (`4096` bytes exact): `bios9.bin` (also checks `biosnds9.rom`, `bios9.rom`, `nds_bios_arm9.bin`).
  2. **ARM7 BIOS** (`16384` bytes exact): `bios7.bin` (also checks `biosnds7.rom`, `bios7.rom`, `nds_bios_arm7.bin`).
  3. **DS Firmware** (`131072` / `262144` / `524288` bytes, must pass `Firmware::IsBootable()`): `firmware.bin` (also checks `nds_firmware.bin`, `firmware.rom`, `fw.bin`).
- **Working copy:** The user's dump in `/data/bios/firmware.bin` is never modified; on first boot, `pixelado-core-bananads` creates a per-handheld working copy at `${BANANADS_DATA}/firmware/firmware.bin` (`firmware.user_copy`), patches blanked Wi-Fi calibration if needed, and writes the handheld's unique `wifi_mac()`.

### 1.5 Build System & `aarch64` Cross-Compilation
- **Script:** `pixelado-cores/cores/nds/bananads/build/build.sh` (runs `fetch-sources.sh` + `release-build.sh` inside Docker `--platform linux/amd64` on `debian:trixie-slim`, then `package.sh`).
- **Toolchain:** Bootlin `aarch64--glibc--stable-2025.08-1` targeting `cortex-a55` with `-DBANANADS_LAN=ON`, `-DBANANADS_KMS=ON`, `-DBANANADS_ALSA=ON`, `-DBANANADS_SDL=OFF`, `-DBANANADS_JIT=melonds`, `-DBANANADS_LTO=ON`.
- **Linking model (`release-build.sh:68-97,120-137`):**
  - **Statically linked:** `libenet.a` (1.3.18), `libslirp`, `libstdc++`, `libgcc` (`-static-libstdc++ -static-libgcc`).
  - **Dynamically linked (all present on stock BananaOS rootfs):** `libdrm.so.2`, `libasound.so.2`, `libc.so.6`, `libm.so.6`, `libpthread.so.0`, `libdl.so.2`.
- **Local environment verified:** `docker.exe` and `wsl.exe` are installed on this Windows machine, so both `pixelado-core-bananads` and `banana-ui` can be cross-compiled for `aarch64` Linux in Docker using the Bootlin `aarch64--glibc--stable-2025.08-1` toolchain and verified via `aarch64-linux-readelf -d`.

---

## 2. Audit of `BananaLinux` (Native Launcher)

### 2.1 TF1 + TF2 (`sd2`) DS ROM Discovery & Launch Chain
- **TF1 root:** `/data/roms` (DS folder: `/data/roms/nds`, defined in `system/rootfs/etc/banana/systems.conf:38-44`, `run = /usr/libexec/banana/run-nds %ROM%`, `perf = superdrastic`).
- **TF2 (`sd2`) mount & discovery:**
  - `system/rootfs/usr/libexec/banana/sd2:7,50-64` mounts TF2 at **`/run/sd2`** (not `/mnt/sd2`) and writes `/run/sd2/roms` into `/run/banana/sd2/roms`.
  - `Library::sd2RomsPath()` (`ui/src/library.cpp:586-593`) and `Library::roots()` (`ui/src/library.cpp:595-601`) return `{ "/data/roms", "/run/sd2/roms" }`.
  - `Library::scan()` (`ui/src/library.cpp:746-785`) populates `Game::path` with the exact absolute filesystem path (`/data/roms/nds/...` or `/run/sd2/roms/nds/...`) and prefixes `Game::rel` with `@sd2/` for TF2 entries.
- **Full stock DS launch chain (untouched by our integration):**
  1. `banana-ui` (`ui/src/main.cpp:3631-4085`, `runGame` lambda) substitutes `%ROM%` (`shellQuote(lib.gameAt(game).path)`) into `sd.run`.
  2. Releases `sound`, `boost`, `input`, and DRM master (`disp.close()`), calls `banana-perf superdrastic`, pauses `banana-fetch` (`nas::pauseRunner`), holds saves (`gamesync::holdSaves`), forks & executes `/bin/sh -c "<cmd>"`, writes `/run/banana/game.pid` for `bananad` (sleep/lid/power), waits via `waitpid`, then reopens DRM/input/audio and restores `banana-perf ui`.
  3. `/usr/libexec/banana/run-nds` checks `/data/banana/nds-per-game.conf` and `nds_emulator` in `/data/banana/settings.conf` (forcing `bananads` for DSi/DSiWare) and `exec`s `run-bananads` or `run-drastic`.
  4. `/usr/libexec/banana/run-bananads` exports BananaOS's DS contract env vars (`BANANADS_TOP`, `BANANADS_TOUCH`, `BANANADS_BIOS=/data/bios`, `BANANADS_SAVE_DIR=/data/saves/nds`, `BANANADS_STATE_DIR=/data/states/nds`, `BANANADS_INPUT_*`, per-game mic/res/timing/cpu/shader, `BANANADS_RENDER_RENDERER=gengis`, `BANANADS_FIRMWARE_NICKNAME`), runs `nds-saves "$1" --prefer sav`, unpacks `.zip`/`.7z` via `nds-unpack`, and `exec`s `/usr/bin/bananads "$ROM"`.

### 2.2 Per-Game Options Menu & Reusable UI Primitives
- **Trigger:** Pressing `X` on a game in `rnds::UI::LIBRARY` (`ui/src/main.cpp:3267-3288`) calls `settingsView.openGame(...)`, setting `page = GAME`.
- **Per-game state (`ui/src/settings.h:401-462`, `ui/src/settings.cpp:7232-7686`):**
  - `enum PgRow` lists per-game rows; for `nds == true`, `pgRows` currently starts with `{ PG_EMU, PG_SHADER, PG_RES, PG_3D, PG_MIC, PG_TIMING, PG_CPU, ... }`.
  - `pgPath` already holds the exact full path to the ROM on either TF1 (`/data/roms/nds/...`) or TF2 (`/run/sd2/roms/nds/...`).
  - `pgRom` holds the ROM filename; `pgTitle` holds the display title.
- **Reusable `Settings` UI primitives (zero new dependencies):**
  - **Subpage state machine:** `enum Page` (`ui/src/settings.h:294`), dispatched in `Settings::press(Key)` (`settings.cpp:2033`), `Settings::touch(float, float, bool)` (`2267`), and `Settings::renderPage()` (`3311`).
  - **Screen rendering:** `beginScreen(0)` (top panel: title, local IP, status/help, warnings) and `beginScreen(1)` (bottom panel: scrollable `box("pick"/"slot", ...)` rows + `drawChips` for `B Back` / `A Select`). Existing theme icon `together.png` / `nds.png` available via `icon(...)`.
  - **On-screen keyboard (IP entry):** `Page::KEYBOARD` (`startEntry()` / `finishEntry()`, `settings.h:465-475`, `settings.cpp:7688-7950`). Already supports IP/address entry (`ENTRY_HS_ADDR` / `ENTRY_HS_URL` with `urlKeys()` symbol layout).
  - **Modal warnings / confirmation:** `Settings::askButtons(...)` / `Settings::askTouch(...)` (`settings.cpp:6851-6893`) or inline accent-colored `message` on the top screen (`wrapped(...)`).
  - **Persistence for recent IPs:** `readListFile()` / `writeListFile()` (atomic write helper already used for `/data/banana/homesync-local.txt` at `settings.cpp:7344,7384`) → store up to ~5 recent host IPs in `/data/banana/nds-mp-ips.txt`.

### 2.3 Local Wi-Fi IP Address Retrieval
- **Already implemented directly inside `Settings` (`ui/src/settings.cpp:1438-1452`, `Settings::refreshInfo()`):**
  - Checks `/sys/class/net/wlan0/operstate == "up"`, opens `socket(AF_INET, SOCK_DGRAM, 0)`, calls `ioctl(fd, SIOCGIFADDR, &ifr)` on `"wlan0"`, converts via `inet_ntoa`, and stores in `Settings::ip` (`settings.h:289`).
  - Also fallback-capable via `getifaddrs()` over any non-`lo` `IFF_UP` `AF_INET` interface (as in `ui/src/bshare.cpp:940-954`, which also works over USB Ethernet `eth*` if connected).

### 2.4 Clean Process-Spawn & DRM/KMS/Audio/Input Handoff
- `Settings::Result::LAUNCH` (`ui/src/settings.h:182`) is already handled in `ui/src/main.cpp:3129-3134` (`applySettings`), which calls `launchPath(lib, settingsView.launchPath)` → `runGame(g)`.
- **Minimal-diff launch hook:** Add a one-shot launch override struct on `Settings` (e.g. `struct LaunchOverride { std::string runCmd; std::vector<std::pair<std::string, std::string>> env; bool skipCompanion = false; };`) consumed and cleared by `main.cpp`:
  1. When the user chooses a Multiplayer action in `Page::MULTIPLAYER`, `Settings` sets `launchPath = pgPath`, populates `launchOverride` (pointing to our multiplayer launcher + `BANANADS_WIFI_LOCAL=...`, `BANANADS_WIFI_LOCAL_PLAYERS=...`, `BANANADS_WIFI_LOCAL_JOIN_RETRY_S=30`, `BANANADS_WIFI_LAZY=1`, and `BANANADS_MP_BOOT=firmware` if Download Play client), calls `close()`, and returns `Settings::LAUNCH`.
  2. `applySettings` in `main.cpp` moves `settingsView.launchOverride` into a local one-shot variable and calls `launchPath(lib, settingsView.launchPath)` (which matches `lib.shelf(s).games[i].path` across both TF1 and TF2).
  3. `runGame(g)` checks the one-shot override: if set, uses `override.runCmd` instead of `sd.run` (skipping `pickRun` and DS companion overlay), exports `override.env` in the forked child before `execl("/bin/sh", ...)`, and clears the override.
  4. **Inherited for free:** clean DRM/KMS/input/ALSA teardown & reopen, `banana-perf superdrastic` / `ui` switching, `bananad` `/run/banana/game.pid` tracking, `banana-fetch` pause/resume, `gamesync` save locking, and playtime recording.

---

## 3. Proposed Data Flow & UI Architecture

```
Library (TF1 /data/roms/nds & TF2 /run/sd2/roms/nds)
  └─ Press X on DS game → Settings::openGame(..., pgPath) → Page::GAME
       └─ Select "Multiplayer" (new PgRow::PG_MP, nds-only) → Page::MULTIPLAYER
            ├─ Top screen:
            │    • Game title & ROM source (TF1 / SD2)
            │    • Local Wi-Fi IP ("Your IP: 192.168.x.x" or "Wi-Fi not connected")
            │    • Mode help text & BIOS/firmware status for Download Play
            └─ Bottom screen rows:
                 1. Host Multi-Card
                      → sets BANANADS_WIFI_LOCAL=host, BANANADS_WIFI_LOCAL_PLAYERS=4
                      → returns Settings::LAUNCH for pgPath
                 2. Host Download Play
                      → validates /data/bios/{bios7.bin, bios9.bin, firmware.bin} (exact sizes)
                      → if missing: shows clear warning dialog listing missing files in /data/bios
                      → if present: sets BANANADS_WIFI_LOCAL=host, returns Settings::LAUNCH for pgPath
                 3. Join Multi-Card  (or "Join Game")
                      → picks from recent IPs (/data/banana/nds-mp-ips.txt) or opens Page::KEYBOARD (ENTRY_MP_IP)
                      → saves IP to recent list, sets BANANADS_WIFI_LOCAL=join:<ip>,
                        BANANADS_WIFI_LOCAL_JOIN_RETRY_S=30, returns Settings::LAUNCH for pgPath
                 4. [Proposed] Join Download Play (DS Menu)
                      → validates /data/bios/{bios7.bin, bios9.bin, firmware.bin} (exact sizes)
                      → picks/enters host IP (or Auto Join)
                      → sets BANANADS_MP_BOOT=firmware, BANANADS_WIFI_LOCAL=join:<ip> (or autojoin),
                        BANANADS_WIFI_LOCAL_JOIN_RETRY_S=30, returns Settings::LAUNCH
                                     │
                                     ▼
            main.cpp::applySettings(Settings::LAUNCH) → runGame(g)
              └─ Releases audio/input/DRM, sets banana-perf superdrastic, writes game.pid
              └─ Spawns: /data/banana/mp/run-nds-mp (if present) else /usr/libexec/banana/run-nds-mp "<pgPath>"
                   ├─ Reuses BananaOS DS settings (buttons, mic default plug, shader, 3D res, timing, nickname)
                   ├─ Forces BANANADS_RESUME_ON_START=off, BANANADS_RESUME_ON_QUIT=off, BANANADS_WIFI_LAZY=1
                   ├─ Isolates states to /data/states/pixelado-core-bananads & logs to /data/banana/logs/bananads-mp
                   ├─ Keeps saves shared in /data/saves/nds (runs nds-saves & nds-unpack for ROMs; skipped for @firmware)
                   └─ execs pixelado-core-bananads (checks /data/banana/mp/pixelado-core-bananads, then /usr/bin/pixelado-core-bananads)
```

---

## 4. Blockers, Quirks & Key Decisions Needed Before Phase 2

No hard blockers prevent standalone integration without Pixelado Party. Please confirm the following **3 design decisions** and note the **4 core quirks** before Phase 2 starts:

### Decision Points (Please Confirm)
1. **DS Download Play Guest Mode (`Join Download Play`):**
   - **Audit finding:** In `pixelado-core-bananads` (`emu.cpp`, `0001:1463-1503, 1763-1895`), `bios7.bin` (16 KB), `bios9.bin` (4 KB), and `firmware.bin` (128/256/512 KB) are **strictly required when booting `@firmware` (the DS Home Menu for a Download Play *client*)**, whereas a **Download Play *host*** boots its `.nds` ROM directly with FreeBIOS.
   - **Proposal:** Keep the BIOS/firmware check + warning on **Host Download Play** (as requested, so users are reminded both sides/DLP setup need real BIOS/firmware) **AND** add a 4th row **Join Download Play** that checks `bios7.bin`, `bios9.bin`, `firmware.bin` and launches `@firmware` in `join:<ip>` (or `autojoin`) mode so a guest handheld can actually receive a Download Play game without needing the ROM loaded in slot 1.
   - *Please confirm:* Include **Join Download Play** as a 4th row (recommended), or keep strictly 3 rows (`Host Multi-Card`, `Host Download Play`, `Join Game`)?
2. **Core Binary Path & Rootfs Deployment Model:**
   - **Audit finding:** BananaOS's root filesystem (`/usr/bin/banana-ui`, `/usr/libexec/banana/*`) is a **read-only squashfs** (`banana-root-a` / `-b`), while `/data` (the `BANANA` exFAT partition) is read-write and executable (`fmask=0000,dmask=0000`).
   - **Proposal:**
     - Place `pixelado-core-bananads` on the `BANANA` partition at `/data/banana/mp/pixelado-core-bananads` (with fallback lookup to `/usr/bin/pixelado-core-bananads` for full Buildroot images).
     - Install `run-nds-mp` in `system/rootfs/usr/libexec/banana/run-nds-mp` (and have `banana-ui` prefer `/data/banana/mp/run-nds-mp` if present on the `BANANA` partition for easy iteration).
     - For `banana-ui`, cross-compile `aarch64` `banana-ui` and document both full rootfs/OTA deployment and live SSH `mount --bind` testing from `/data/banana/mp/banana-ui`.
3. **Host Player Count (`wifi.local_players`):**
   - Default to `4` players (or optionally expose a `Players: 2..16` choice row on the Multiplayer page). Recommendation: default `4` (or simple `2 / 3 / 4 / 8` cycle row) — let me know if you want the selector row or fixed `4`.

### Known Core Quirks Handled by Our Integration
1. **No remote-pause overlay without `party.fd` (`patches/bananads/0004:375-381,397`):** When Player A opens their in-game menu, Player B pauses cleanly over ENet (`Cmd_HoldState`) so the link stays alive, but `bmenu_wait()` is a stub — Player B's screen simply freezes until Player A closes their menu (no "Waiting for..." banner). Not a blocker; documented in the test checklist.
2. **`bananads.conf` runtime mutation (`0001:1068-1091,1403-1418`):** `pixelado-core-bananads` writes `wifi.local = ...` back to `${BANANADS_DATA}/bananads.conf` on mode changes/disconnects. Our `run-nds-mp` always sets `BANANADS_WIFI_LOCAL` via environment (which overrides `bananads.conf`), and stock `/usr/bin/bananads` has LAN compiled out so it ignores `wifi.local`.
3. **Quick Resume vs. Multiplayer (`0001:3232-3234`):** `run-nds-mp` will unconditionally export `BANANADS_RESUME_ON_START=off` and `BANANADS_RESUME_ON_QUIT=off`, and isolate states to `/data/states/pixelado-core-bananads` so stock single-player resume states are never touched.
4. **Join Startup Race & Wi-Fi Check:** `run-nds-mp` exports `BANANADS_WIFI_LOCAL_JOIN_RETRY_S=30` so clients retry automatically if launched before the host, and `Page::MULTIPLAYER` blocks launch with a clear message if `wlan0` (and fallback non-`lo` IPv4 interface) has no IP address.

---

## 5. Checklist of Files to Add / Modify in Phase 2

### `pixelado-cores`
- **No source patches required** for TF1/TF2 ROM paths or BIOS overrides (`pixelado-core-bananads` already accepts arbitrary paths, `BANANADS_BIOS`, `BANANADS_WIFI_LOCAL`, `BANANADS_BOOT`, etc.).
- **Build artifact (Phase 2 verification):** Run `pixelado-cores/cores/nds/bananads/build/build.sh` in Docker to produce `cores/nds/bananads/dist/pixelado-core-bananads` and verify dynamic deps with `aarch64-linux-readelf -d`.

### `BananaLinux`
| Action | File | Exact Changes |
|---|---|---|
| **Add** | `BananaLinux/system/rootfs/usr/libexec/banana/run-nds-mp` | POSIX `ash` wrapper script modeled on `run-bananads` (leaving `run-bananads` untouched): resolves `pixelado-core-bananads` (`/data/banana/mp/` → `/usr/bin/`), sets BananaOS DS contract env vars, disables Quick Resume, isolates states (`/data/states/pixelado-core-bananads`) & logs (`/data/banana/logs/bananads-mp`), skips `nds-saves`/`nds-unpack` for `@firmware`, sets `BANANADS_WIFI_LAZY=1`, and `exec`s `pixelado-core-bananads`. |
| **Add** | `BananaLinux/ui/src/settings_mp.cpp` | New `Settings` implementation file (following `settings_homesrv.cpp` / `settings_servers.cpp` pattern): `openMultiplayer()`, `pressMultiplayer()`, `touchMultiplayer()`, `renderMultiplayer()`, `mpBiosMissing()` (checks `bios7.bin` 16 KB, `bios9.bin` 4 KB, `firmware.bin` 128/256/512 KB in `/data/bios`), `mpLocalIp()`, recent-IP persistence (`/data/banana/nds-mp-ips.txt`), and launch-override builder. |
| **Modify** | `BananaLinux/ui/src/settings.h` | Add `struct LaunchOverride` + `launchOverride` member; add `PG_MP` to `enum PgRow`; add `MULTIPLAYER` to `enum Page`; add `ENTRY_MP_IP` to `enum Entry`; declare `openMultiplayer`, `pressMultiplayer`, `touchMultiplayer`, `renderMultiplayer`, and multiplayer state fields. |
| **Modify** | `BananaLinux/ui/src/settings.cpp` | Include `PG_MP` in `pgRows` for `nds == true` in `openGame()`; handle `PG_MP` in `pressGame()`, `touchGame()`, `gameHelpOf()`, `renderGame()`; wire `Page::MULTIPLAYER` into `press()`, `touch()`, `renderPage()`; wire `ENTRY_MP_IP` into `urlKeys()` and `finishEntry()` (IPv4 validation + save to recent list + launch). |
| **Modify** | `BananaLinux/ui/src/main.cpp` | In `applySettings(Settings::LAUNCH)` and `runGame(g)`, consume one-shot `settingsView.launchOverride` to run `run-nds-mp %ROM%` with the multiplayer env vars and skip `pickRun` / DS companion overlay; keep stock launch path completely untouched when override is empty. |
| **Modify** | `BananaLinux/ui/Makefile` | Append `src/settings_mp.cpp` to `SRC`. |

### Phase 2 Verification Plan
1. `sh -n` and `shellcheck -s dash` on `system/rootfs/usr/libexec/banana/run-nds-mp`.
2. Host build & unit/headless verification of `banana-ui` (`make -C ui host`).
3. `aarch64` cross-compilation of both `pixelado-core-bananads` (via `build.sh` in Docker) and `banana-ui` (via Bootlin `aarch64--glibc--stable-2025.08-1` + arm64 sysroot in Docker).
4. Shared library dependency verification using `aarch64-linux-readelf -d` on both binaries (confirming zero unexpected/missing `.so` dependencies relative to BananaOS rootfs).
5. Output concise deployment checklist (exact paths on the `BANANA` partition + step-by-step Host & Join Wi-Fi test instructions).
