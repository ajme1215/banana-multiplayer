# DS Multiplayer Hardening & Transport Audit (`MP_HARDENING_PLAN.md`)

> **Status:** Phase 1 Read-Only Audit Complete — **STOPPED awaiting approval before Phase 2 edits.**
> Zero files inside `pixelado-cores/` or `BananaLinux/` were modified.

---

## Executive Summary

| # | Upgrade Area | Can Work on Stock BananaOS via SSH? | Custom BananaOS Kernel / Rootfs Rebuild Needed? | Verdict |
|---|---|---|---|---|
| **1** | **Fast-Forward Lockout** | **Yes (full fix)** — rebuild & SSH-deploy `pixelado-core-bananads` + `run-nds-mp` to `/data/banana/mp/` | **No** | Must patch `pixelado-cores` (`frontend_kms.cpp`) because `F + X` is hardcoded and cannot be disabled by env/config alone; also sanitize `BANANADS_INPUT_*` in `run-nds-mp`. |
| **2** | **Menu Sync & ENet Timeouts** | **Yes (full fix)** — rebuild & SSH-deploy `pixelado-core-bananads` + `run-nds-mp` to `/data/banana/mp/` | **No** | Root causes identified in `LAN.cpp`, `Wifi.cpp`, and `frontend_kms.cpp`: unconfigured ENet 5 s default timeout, missing Host-side `HoldMask`/`MP_HoldWait` pause inside `RecvReplies()`, `room_pause()` exit skipping `service_net()`, and tight 3 s `kHostGoneMS`. |
| **3** | **Routerless Car / Hotspot Mode (Wi-Fi AP)** | **Not with stock rootfs binaries** (only possible via SSH if side-loading cross-compiled `hostapd` + `udhcpd`/`dnsmasq` into `/data/banana/mp/`) | **Recommended (Rootfs only; stock kernel `rtw88_8821cs` already supports AP mode)** | Stock rootfs lacks `hostapd`, `dnsmasq`, BusyBox `udhcpd`, and `wpa_supplicant` `CONFIG_AP`. Enable `BR2_PACKAGE_HOSTAPD=y` (and/or `BR2_PACKAGE_WPA_SUPPLICANT_AP_SUPPORT=y`), `CONFIG_UDHCPD=y` (or `BR2_PACKAGE_DNSMASQ=y`), and `BR2_PACKAGE_IW=y`. |
| **4** | **USB-C to USB-C Networking (`g_ether` / `cdc_ether`)** | **No** — stock kernel explicitly disables all USB gadget functions | **Yes (Kernel rebuild required; optional DTS tweak for bare C-to-C VBUS)** | **Physically possible on OTG port** (`dr_mode = "otg"`, `CONFIG_USB_DWC3_DUAL_ROLE=y`, host `CONFIG_USB_NET_CDCETHER=y` already built in). **Hardware caveat:** No Type-C CC/PD controller exists in DTS; **OTG adapter + A-to-C cable** is confirmed viable, while a **bare passive C-to-C cable** requires software role-forcing + verifying RK817 `otg_switch` VBUS wiring on hardware. |

---

## 1. Fast-Forward Lockout

### Audit Findings (`pixelado-cores` & `BananaLinux`)
In `pixelado-cores/cores/nds/bananads/patches/bananads/0001-LAN-multiplayer-the-Party-session-and-DS-Download-Play.patch` and `0002-Party-room-rejoin-latency-echo-and-live-settings.patch`, fast-forward (`g_ff`) is triggered through **three distinct paths** in `bananads/src/frontend_kms.cpp`:

1. **Pad button toggle (`PAD_FF` / `ff`):**
   - `pad_buttons[]` (`0001:2195`) defaults `input.r2` to `PAD_FF`.
   - `BananaLinux/system/rootfs/usr/libexec/banana/nds-buttons:17` also defaults `r2` to `ff`, and `run-nds-mp:67` unconditionally exports `BANANADS_INPUT_L2/R2/L3/R3` from `nds-buttons` — meaning **R2 is actively bound to fast-forward right now in multiplayer**.
   - In `pad_set()` (`0001:2865`): `case PAD_FF: if (down) ff_toggle(); break;`
2. **Pad button hold (`PAD_FFHOLD` / `ffhold`):**
   - Any of the 16 pad buttons (`input.<button>` in `/data/bananads/bananads.conf` or `BANANADS_INPUT_*`) can be set to `ff` or `ffhold` (`0001:299, 2186-2195`).
   - In `pad_set()` (`0001:2866-2869`): `case PAD_FFHOLD: if (down && !g_ff.load()) { g_ff = g_opts.ff_speed; ff_held = true; }`
3. **Hardcoded `F + X` hotkey (`hot && p == P_X`):**
   - In the evdev input loop (`0001:3035-3045`):
     ```cpp
     if (hot && x.value) {  // F + a button: BananaDS's own, not the game's (by the button, whatever its job)
         ...
         else if (p == P_R) in_save = 1;
         else if (p == P_L) in_load = 1;
         else if (p == P_X) ff_toggle();
     ```
   - `F + R` and `F + L` (savestates) are explicitly blocked during multiplayer (`if ((sv || ld) && emu.mp_active())`, `0001:2492-2495`), **but `F + X` (`ff_toggle()`) has no multiplayer guard at all** and cannot be remapped or disabled via `bananads.conf` or any environment variable (`0001:299, 2184`: *"F + a button, HOME and the menu's own keys never change"*).
   - `ff_toggle()` (`0002:319`) unconditionally sets `g_ff = g_ff.load() ? 0 : g_opts.ff_speed;`, and the emulator loop (`0001:2520-2523`) applies `pace.set_speed(ff ? ff : 1)`.

### Verdict & Recommended Fix
- **Can `run-nds-mp` disable fast-forward purely via env/config?** **No.** `run-nds-mp` can neutralize the default `R2` trigger by replacing `ff`/`ffhold` with `none` when exporting `BANANADS_INPUT_L2/R2/L3/R3`, **but it cannot block `F + X`** or arbitrary `input.<other_button> = ff|ffhold` entries in `bananads.conf`.
- **Recommended Phase 2 changes (both deployable immediately over SSH):**
  1. **Patch `pixelado-cores` (`bananads/src/frontend_kms.cpp`, new patch `0009`):**
     - Define a helper `mp_ff_locked()` that returns `true` whenever `cfg.str("wifi.local", "auto") != "off"` **or** `emu.mp_active()` **or** `emu.lan_status().mode != Emu::LanMode::Off`.
     - Hard-ignore fast-forward in `ff_toggle()`, `PAD_FF`, `PAD_FFHOLD`, and `F + X` when `mp_ff_locked()` is true (optionally showing a brief `bmenu_popup("Fast-forward disabled", "Locked during multiplayer", 1800)` on `F + X` / `PAD_FF` so the user gets feedback, matching the existing `F + R`/`F + L` savestate popup).
     - As a belt-and-suspenders invariant in the emulator thread loop (`if (mp_ff_locked() && ff)`), force `g_ff = 0; ff = 0; pace.set_speed(1);`.
  2. **Update `run-nds-mp` (`BananaLinux/system/rootfs/usr/libexec/banana/run-nds-mp`):**
     - Also filter `ff`/`ffhold` → `none` when exporting `BANANADS_INPUT_L2/R2/L3/R3` so `R2` is cleanly unbound even if tested against an unpatched binary.

---

## 2. Menu Sync & ENet Timeouts

### Audit Findings (`patches/bananads/` & `patches/melonds/`)

#### A. ENet Timeout Configuration (`melonds/0003` & `LAN.cpp`)
- `enet_peer_timeout` and `ENET_PEER_TIMEOUT_*` are **never called anywhere** in `patches/melonds/` or `patches/bananads/`.
- `melonds/0003` (`PeerNoThrottle()`, lines 82–95) only disables ENet's unreliable packet throttle (`enet_peer_throttle_configure(..., 0)`).
- As a result, all peers inherit ENet 1.3.18's compile-time defaults:
  - `ENET_PEER_TIMEOUT_LIMIT = 32`
  - **`ENET_PEER_TIMEOUT_MINIMUM = 5000` ms (5 s)**
  - `ENET_PEER_TIMEOUT_MAXIMUM = 30000` ms (30 s)
  - `ENET_PEER_PING_INTERVAL = 500` ms
- When a peer experiences a brief Wi-Fi jitter burst or power-save stall (`rtw88.conf` leaves light power save enabled) while reliable packets (`Cmd_Hold` / `Cmd_HoldState`) or pings are in flight, ENet can drop the peer in as little as **5 s**. Once ENet emits `ENET_EVENT_TYPE_DISCONNECT`, `Emu::lan_refresh()` (`bananads/0001:1280-1305`) in `join:<ip>` mode permanently kills the session (`lan_stop()`, sets `mode = Off`, writes `wifi.local = off` to `bananads.conf`, clears `lan_rejoin_addr_`).

#### B. Why Opening the In-Game Menu Triggers a Disconnect (`Cmd_Hold` / `Cmd_HoldState` Trace)
Inspecting `melonds/0001`, `0002`, `0010`, `0013`, `0014` and `bananads/0004`, `0007`, `0008` reveals **four specific synchronization bugs** in the room-pause flow:

1. **Asymmetric mid-frame pause — Host does NOT pause inside `LAN::RecvReplies()` when a Client opens its menu (`melonds/0010`, `0013`, `0014`):**
   - `melonds/0014` added `Platform::MP_HoldWait()` **only on the client side** (`Wifi::CheckRX(2)` when `IsMPClient && rxlen == 0`).
   - When a **Client** opens its menu and sends `Cmd_Hold(1)` (`melonds/0013:144-146`), the **Host** often receives `Cmd_Hold(1)` inside `ProcessLAN(2)` while blocked inside `LAN::RecvReplies()` waiting for that Client's MP reply.
   - `ProcessHostEvent` sets `HoldMask` and broadcasts `Cmd_HoldState`, **but `LAN::RecvReplies()` never checks `HoldMask` and never calls `MP_HoldWait()`**.
   - Consequently, the Host burns the full **`BANANADS_LAN_GRACE_MS` (300 ms)** resending the CMD every 20 ms to a paused client, increments `MPMissCount[client]`, and returns `timedout = true` (`clientfail`) to the DS game.
   - Because `Emu::run_frame()` only calls `lan_hold_tick()` once per frame (`bananads/0004:2760`), if the DS game issues multiple MP CMD exchanges in the remainder of that frame, the Host stalls `N × 300 ms` and hands consecutive wireless link failures to the DS game before finally pausing at frame end — causing DS titles (Mario Kart DS, Mario Party DS, Pokémon) to drop the wireless match.
2. **Menu-close race — `room_pause()` exits WITHOUT flushing `Cmd_Hold(0)` / `Cmd_HoldState(0)` (`bananads/0008:2578-2587`):**
   - When the menu closes, `open_menu()` sets `emu.room_hold_set(false)` and `pause_req = false`, then calls `pcv.notify_all()`.
   - Inside `room_pause()`:
     ```cpp
     while (held()) {
         pcv.wait_for(l, std::chrono::milliseconds(10));
         if (!held()) break;
         l.unlock();
         emu.service_net();
         l.lock();
     }
     paused = false;
     l.unlock();
     emu.net_resumed();
     ```
   - `if (!held()) break;` exits immediately **without calling `emu.service_net()`**. On a Host closing its menu, emulation resumes and fires the next frame's MP CMDs at the exact same instant `Cmd_HoldState(0)` is finally sent in `run_frame()` — before the Client has woken from its 10 ms `room_pause()` poll! That immediately triggers reply timeouts / `clientfail` right as play resumes.
3. **Aggressive client host-gone cutoff (`kHostGoneMS = 3000` ms, `melonds/0001:548`) & `pause_game()` 2 s timeout (`bananads/0004:2760`):**
   - If `Cmd_HoldState(1)` is delayed by Wi-Fi jitter when the Host pauses, after `400 ms` (`HostQuietStepMS() = grace + 100`, `melonds/0010:109`) the Client starts stepping emulated time forward 16 ms/timeout, and at **`3000 ms` (`kHostGoneMS`)** it permanently clears `IsMP = false; IsMPClient = false;` (*"the host has sent nothing for 3000 ms: no longer a MP client"*).
   - Meanwhile, on the console opening the menu, `open_menu()` waits only **2 s** in `pause_game()` (`bananads/0004:2760`), and does not flush `Cmd_Hold(1)` until the emulator thread finishes its current frame (which can be stalled inside `RecvReplies()`).
4. **Standalone `bmenu_wait()` stub UX issue (`bananads/0004:397, 2799-2805`):**
   - Without Pixelado Party (`party.fd` unset), `menu.c`'s `bmenu_wait()` returns `-1`, so the waiting peer enters `while (emu.room_hold_others() > 0 && ...) usleep(20000);` — freezing both screens silently with zero indication that the other player opened their menu (and ignoring button presses until the peer exits).

### Recommended Adjustments (Exact Values & Patches)
All deployable immediately over SSH via a rebuilt `pixelado-core-bananads` + updated `run-nds-mp`:

1. **ENet Peer Timeouts (`melonds/src/net/LAN.cpp`, new patch `0015`):**
   - In `PeerNoThrottle()` (renamed/expanded to `PeerConfigure(ENetPeer* peer)`, already called at all 3 `ENET_EVENT_TYPE_CONNECT` sites in `StartClient`, `ProcessHostEvent`, and `ProcessClientEvent`):
     - `enet_peer_timeout(peer, 32, 15000, 30000);` (raises minimum disconnect timeout from **5 s → 15 s** to ride out Wi-Fi jitter/roaming/menu transitions, while keeping **30 s** maximum cleanup for genuinely dead peers; optionally overridable via `BANANADS_LAN_ENET_TIMEOUT_MIN_MS` / `_MAX_MS`).
     - `enet_peer_ping_interval(peer, 500);` (keepalive pings every 500 ms so ENet detects recovery rapidly during `room_pause()`'s 10 ms `service_net()` loop).
2. **Host-Side Mid-Frame Pause in `LAN::RecvReplies()` (`melonds/src/net/LAN.cpp`, patch `0015`):**
   - In `LAN::RecvReplies()`, inside the `RXQueue.empty()` path: if `(HoldMask & ~(1 << MyPlayer.ID)) != 0`, immediately call `Platform::MP_HoldWait(userdata)` (passing `userdata` or invoking the hold callback), reset `waitstart = Platform::GetUSCount()` + `nextresend`, resend the current CMD (`ResendCmd()`) once resumed, and continue waiting — **zero `MPMissCount` increment, zero `clientfail` delivered to the DS game**.
   - Also allow `Wifi::CheckRX(2)` to pass a longer `kHostGoneMS` (**8000 ms** default, tunable via `BANANADS_LAN_HOST_GONE_MS`, up from 3000 ms) so brief Wi-Fi jitter never tears down `IsMPClient`.
3. **Flush Hold State on `room_pause()` Exit + Post-Resume Settling (`bananads/src/frontend_kms.cpp`, patch `0009`):**
   - Immediately call `emu.service_net()` after the `while (held())` loop exits (before `emu.net_resumed()`), flushing `Cmd_Hold(0)` / `Cmd_HoldState(0)` onto the wire at once.
   - When the Host releases its own hold (`ours && is_host`), sleep a tiny 25–30 ms settle window (servicing net) after sending `Cmd_HoldState(0)` so Clients wake from their 10 ms `room_pause()` loop *before* the Host's first post-resume MP CMD hits the wire.
   - Increase `pause_game()` wait timeout from 2 s to 4 s so a mid-jitter frame never aborts menu opening.
   - *(Optional polish in `menu.c`)*: Implement a minimal `bmenu_wait()` overlay showing `"Paused — waiting for <name>..."` (allowing `F`/`HOME` to open local menu or quit) instead of returning `-1` to a silent frozen frame.
4. **Immediate `run-nds-mp` env tuning (SSH-deployable even before core rebuild):**
   - Export `BANANADS_LAN_GRACE_MS=${BANANADS_LAN_GRACE_MS:-500}` (up from 300 ms default in `melonds/0010`) for extra Wi-Fi jitter resilience.

---

## 3. Routerless Car / Hotspot Mode (Wi-Fi AP)

### Audit Findings (`BananaLinux`)

| Component | Current Status in `BananaLinux` | File / Line Evidence |
|---|---|---|
| **Kernel Wi-Fi stack & driver (`rtw88_8821cs`)** | **READY on stock kernel** | `linux-rocknix.config:1641,1651,2355-2376`: `CONFIG_CFG80211=y`, `CONFIG_MAC80211=y`, `CONFIG_RTW88=m`, `CONFIG_RTW88_SDIO=m`, `CONFIG_RTW88_8821CS=m`. `rtw88` (`mac80211`) supports `NL80211_IFTYPE_AP` on 2.4 GHz (channels 1/6/11, HT20). `/etc/modprobe.d/rtw88.conf` already disables deep LPS (`disable_lps_deep=y`). |
| **`hostapd`** | **NOT installed** | Absent from `banana_rgds_defconfig`, `banana_rgds_plus_defconfig`, and `banana_universal_defconfig`. |
| **`dnsmasq`** | **NOT installed** | Absent from all 3 defconfigs. |
| **BusyBox `udhcpd`** | **NOT enabled** | `busybox.fragment` does not enable `CONFIG_UDHCPD` (and Buildroot 2026.02.3's default BusyBox config has `CONFIG_UDHCPC=y` only, `# CONFIG_UDHCPD is not set`). |
| **`wpa_supplicant` AP mode (`mode=2`)** | **Compiled OUT** | Defconfigs (`banana_rgds_defconfig:118-121`, `banana_universal_defconfig:119-122`) enable `BR2_PACKAGE_WPA_SUPPLICANT`, `_WPA3`, `_CLI`, `_AUTOSCAN`, **but NOT `BR2_PACKAGE_WPA_SUPPLICANT_AP_SUPPORT`**. Without it, Buildroot strips `CONFIG_AP` (and `CONFIG_IBSS_RSN`). |
| **`iw`** | **NOT installed** | Absent from all 3 defconfigs (only BusyBox `ip` + `wpa_cli` exist). |
| **Stock Wi-Fi scripts** | Station-only | `system/rootfs/usr/libexec/banana/wifi` only manages station-mode `wpa_supplicant` + `udhcpc` (with `flock` on `/run/banana/wifi.lock`). |

#### Note on IBSS (`mode=1` ad-hoc) on Stock Rootfs
Stock `wpa_supplicant` can technically create an *unencrypted* IBSS (`mode=1`) cell with static IPs (no DHCP). However, Pixelado's own RG DS / RG DS Plus field notes (`bananads/0001:93-130`) document severe **`rtw88_8821cs` + `mac80211` IBSS bugs** (cell splits into two unmerged BSSIDs under load; host cell becomes invisible after 30 s alone; open/unencrypted because IBSS RSN is compiled out). **True Infrastructure AP mode is strongly preferred** — it works reliably with 2–4+ BananaOS consoles using stock `wpa_supplicant` station mode (and even phones/laptops running melonDS).

### Verdict: Stock Rootfs vs. Custom BananaOS Rebuild
- **Can true Wi-Fi AP / Hotspot mode work using only stock rootfs binaries + `/data/banana/mp/` shell scripts?**
  - **No.** None of `hostapd`, `dnsmasq`, `udhcpd`, or `wpa_supplicant` `CONFIG_AP` exist on stock rootfs.
  - **Workaround for immediate SSH testing (no kernel rebuild needed):** Because the **stock kernel's `rtw88_8821cs` + `mac80211` already supports AP mode**, we *could* cross-compile `hostapd` + `dnsmasq` (or BusyBox `udhcpd`) for `aarch64` glibc and stage them in `/data/banana/mp/` alongside a hotspot toggle script.
- **Recommended permanent Buildroot changes (Custom BananaOS Rootfs Rebuild — all 3 defconfigs + `busybox.fragment`):**
  1. **Option 3A (Best reliability & WMM AC_VO support for DSCP 46):**
     - In `banana_rgds_defconfig`, `banana_rgds_plus_defconfig`, `banana_universal_defconfig`:
       ```kconfig
       BR2_PACKAGE_HOSTAPD=y
       BR2_PACKAGE_HOSTAPD_DRIVER_NL80211=y
       BR2_PACKAGE_IW=y
       ```
       *(Note: `hostapd` allows explicit `wmm_enabled=1`, `ap_isolate=0`, `ht_capab`, and `wpa=2` CCMP on 2.4 GHz ch 1/6/11 — ideal for DS multiplayer's DSCP 46 WMM voice queue.)*
     - In `buildroot/board/rgds/busybox.fragment` (zero-bloat DHCP server, ~8 KB):
       ```kconfig
       CONFIG_UDHCPD=y
       ```
       *(Alternatively `BR2_PACKAGE_DNSMASQ=y` if we prefer `dnsmasq`'s CLI/lease handling over `udhcpd`, though `udhcpd` is tiny and matches BananaOS's existing BusyBox `udhcpc`.)*
  2. **Option 3B (Lightest rootfs footprint — reuse `wpa_supplicant` with `mode=2`):**
     - In all 3 defconfigs:
       ```kconfig
       BR2_PACKAGE_WPA_SUPPLICANT_AP_SUPPORT=y
       ```
     - Plus `CONFIG_UDHCPD=y` in `busybox.fragment`.
     - *(Note: We can enable both `BR2_PACKAGE_HOSTAPD=y` and `BR2_PACKAGE_WPA_SUPPLICANT_AP_SUPPORT=y`, or pick `hostapd` + `udhcpd` as the single clean stack.)*
  3. **Runtime script contract (safe coexistence with BananaOS Wi-Fi & sleep):**
     - Must acquire `/run/banana/wifi.lock`, stop station `wifi down`, configure `wlan0` with static `10.42.0.1/24`, disable Wi-Fi power save (`iw dev wlan0 set power_save off`), launch `hostapd` (2.4 GHz, e.g. `SSID=BananaDS-XXXX`, WPA2-PSK, `wmm_enabled=1`, `ap_isolate=0`) + `udhcpd` (`10.42.0.10–10.42.0.50`), and cleanly restore normal `/usr/libexec/banana/wifi up` on exit or suspend.

---

## 4. USB-C to USB-C Networking (`g_ether` / `cdc_ether`)

### Audit Findings (`BananaLinux` Device Trees & Kernel Configs)

#### A. Hardware & Device Tree Audit
Both handheld Device Trees (`buildroot/board/rgds/dts/rk3568-anbernic-rg-ds.dts:1255-1297` and `rk3568-anbernic-rg-ds-plus.dts:1319-1361`) have **identical USB OTG definitions**:

```dts
/*
 * The OTG port as Anbernic's own firmware has it: dual-role, the USB2 PHY's ID and VBUS detection picking the role.
 * With nothing plugged in the controller sits idle as a device; its xHCI only runs while a host cable is in, so it
 * is not there to fail a suspend ("Clearing Run/Stop bit failed -110") as a host forced on with no gadget support did.
 */
&usb_host0_xhci {
	dr_mode = "otg";
	extcon = <&usb2phy0>;
	phy-names = "usb2-phy";
	phys = <&usb2phy0_otg>;
	maximum-speed = "high-speed";
	...
	status = "okay";
};
```
And under `&i2c0 -> rk817 -> regulators` (`rg-ds.dts:850-855`, `rg-ds-plus.dts:889-894`):
```dts
otg_switch: OTG_SWITCH {
	regulator-name = "otg_switch";
	regulator-state-mem {
		regulator-off-in-suspend;
	};
};
```

**Key Hardware / DTS Observations:**
1. **`dr_mode` & Role Switch:** `&usb_host0_xhci` (RK3568 Synopsys DWC3) **IS wired and configured as `dr_mode = "otg"`** (USB 2.0 High-Speed, 480 Mbps), with `extcon = <&usb2phy0>` and `phys = <&usb2phy0_otg>`. Dual-role works on this hardware (confirmed by Anbernic stock firmware and BananaOS's own `linux-banana-otg.fragment:2-3`: *"Idle as a device with nothing plugged in; a host while an OTG cable is in"*).
2. **NO Type-C CC/PD Controller in DTS:** Neither DTS defines any USB Type-C controller (`fusb302`, `tcpci`, `usb-c-connector`), and `CONFIG_TYPEC` is not set (`linux-rocknix.config:5430`). Role detection relies on RK3568 `usb2phy0` legacy OTG ID + VBUS sensing, not Type-C DRP CC negotiation.
3. **`otg_switch` VBUS Regulator Not Bound to PHY:** `rk817`'s `otg_switch` regulator is defined in both DTS files, **but `&usb2phy0_otg` does NOT have `phy-supply = <&otg_switch>;`** (and nothing references `&otg_switch` anywhere in the DTS).

#### B. Kernel Config Audit
- **Host side (`cdc_ether` / `cdc_ncm` / `rndis_host`) — ALREADY ENABLED in stock kernel (`linux-rocknix.config`):**
  - `CONFIG_USB_NET_DRIVERS=y` (line 2241)
  - **`CONFIG_USB_NET_CDCETHER=y`** (line 2251)
  - `CONFIG_USB_NET_CDC_NCM=y` (line 2253)
  - `CONFIG_USB_NET_RNDIS_HOST=y` (line 2265)
- **OTG Dual-Role Core — ALREADY ENABLED in stock kernel (`linux-rocknix.config` + `linux-banana-otg.fragment`):**
  - `CONFIG_USB_DWC3=y` (`linux-rocknix.config:5236`)
  - `CONFIG_USB_DWC3_DUAL_ROLE=y` (`linux-banana-otg.fragment:8`)
  - `CONFIG_USB_GADGET=y` (`linux-banana-otg.fragment:7`)
  - `CONFIG_USB_ROLE_SWITCH=y` (`linux-banana-otg.fragment:9`)
  - `CONFIG_EXTCON=y` (`linux-banana-otg.fragment:10`)
  - `CONFIG_CONFIGFS_FS=y` (`linux-rocknix.config:6962`)
- **Peripheral / Gadget Ethernet (`g_ether` / ConfigFS ECM) — DISABLED in stock kernel:**
  - `linux-rocknix.config` had `CONFIG_USB_CONFIGFS=y`, `CONFIG_USB_F_ECM=y`, `CONFIG_USB_CONFIGFS_ECM=y`, `CONFIG_USB_F_NCM=y`, `CONFIG_USB_CONFIGFS_NCM=y` (lines 5379–5395) and `# CONFIG_USB_ETH is not set` (line 5413).
  - **HOWEVER**, `linux-banana-otg.fragment:13` explicitly sets **`# CONFIG_USB_CONFIGFS is not set`**, which strips ALL USB gadget functions (including `usb_f_ecm` / `usb_f_ncm`) from the stock BananaOS kernel!

### Clear Hardware & Implementation Verdict
- **Is USB Networking between two RG DS / RG DS Plus handhelds physically possible?**
  - **YES — with a critical cable/VBUS distinction:**
    1. **Handheld (Host, with USB-C OTG-A adapter + USB-A-to-C cable) ↔ Handheld (Peripheral running `g_ether` / ConfigFS `ecm`):** **CONFIRMED PHYSICALLY SUPPORTED.** The Host's OTG port switches into host mode on an OTG cable (already verified by BananaOS's `linux-banana-otg.fragment`), the Peripheral sits in device mode exposing a `cdc_ether` gadget, and the Host's built-in `CONFIG_USB_NET_CDCETHER=y` immediately creates `usb0`. *(This also gives PC/Android/Steam Deck ↔ Handheld USB networking over a normal USB cable for free!)*
    2. **Direct bare passive USB-C to USB-C cable between two handhelds (no OTG adapter):** **NOT guaranteed out-of-the-box without hardware verification.** Because there is **no Type-C CC/PD controller (`fusb302`/`tcpci`)**, two identical UFP/OTG ports connected by a passive C-to-C cable will not auto-negotiate Host vs. Device over CC, and neither side may drive 5 V VBUS unless:
       - One handheld forces DWC3 role to `host` via sysfs/role-switch (`usb_role_switch` / `dwc3` `mode`) **AND** RK817's `otg_switch` is physically wired to the OTG port's VBUS rail (requiring `phy-supply = <&otg_switch>;` on `&usb2phy0_otg` in both DTS files, to be validated on real hardware — if Anbernic wired CC with fixed 5.1 kΩ Rd and only routes VBUS boost via an external OTG switch/pin, a bare C-to-C cable may still need a USB-C OTG adapter + A-to-C cable).
       - **Important bonus:** Remember `rcS:157` only runs `udhcpc` on `eth*`, not `usb*` — and `settings_mp.cpp:43-58` (`localIpv4()`) ALREADY falls back from `wlan0` to any `IFF_UP` non-loopback IPv4 interface (including `usb0`!), so assigning static point-to-point IPs (`10.42.1.1/24` Host, `10.42.1.2/24` Client) works with zero DHCP overhead and sub-1 ms latency!

- **Exact Kernel / Buildroot / DTS Flags Needed (Custom BananaOS Kernel Rebuild):**
  - In `BananaLinux/buildroot/board/rgds/linux-banana-otg.fragment`:
    - **Recommended (modular `g_ether` + ConfigFS ECM — zero idle cost when unused, load on demand via `modprobe`):**
      ```kconfig
      CONFIG_USB_LIBCOMPOSITE=m
      CONFIG_USB_U_ETHER=m
      CONFIG_USB_F_ECM=m
      CONFIG_USB_ETH=m
      # CONFIG_USB_ETH_RNDIS is not set
      # CONFIG_USB_ETH_EEM is not set
      CONFIG_USB_CONFIGFS=y
      CONFIG_USB_CONFIGFS_ECM=y
      ```
      *(Using `CONFIG_USB_ETH=m` lets a tiny script do `modprobe g_ether host_addr=... dev_addr=...` / `modprobe -r g_ether` cleanly without keeping a gadget bound across sleep; enabling `CONFIG_USB_CONFIGFS_ECM=y` alongside gives flexibility if we ever want composite gadgets. Keep `CONFIG_USB_NET_CDCETHER=y` from `linux-rocknix.config`.)*
    - **Optional DTS addition (for testing bare C-to-C VBUS on hardware):** Add `phy-supply = <&otg_switch>;` to `&usb2phy0_otg` in `rk3568-anbernic-rg-ds.dts` and `rk3568-anbernic-rg-ds-plus.dts` (verify safe suspend behavior so `otg_switch` stays off in suspend — its `regulator-state-mem { regulator-off-in-suspend; }` is already set!).
    - **No extra Buildroot userspace packages required** for USB networking (BusyBox `ip` + `modprobe` already exist; static point-to-point IPs avoid needing DHCP).

---

## 5. Deployment Matrix: Immediate SSH vs. Custom BananaOS Rebuild

### Track A — Deployable Immediately Over SSH (No OS Image Rebuild)
Everything goes into `/data/banana/mp/` (and `BananaLinux` repo branch `nds-multiplayer` for future image builds):
1. **Upgrade 1 (Fast-Forward Lockout):**
   - Patch `pixelado-cores` (`frontend_kms.cpp`) + rebuild `pixelado-core-bananads` → deploy to `/data/banana/mp/pixelado-core-bananads`.
   - Update `run-nds-mp` to also strip `ff`/`ffhold` from `BANANADS_INPUT_*` → deploy to `/data/banana/mp/run-nds-mp`.
2. **Upgrade 2 (Menu Sync & ENet Timeouts):**
   - Patch `pixelado-cores` (`LAN.cpp`, `Wifi.cpp`, `frontend_kms.cpp`, optionally `menu.c` `bmenu_wait()` overlay) + rebuild `pixelado-core-bananads` → deploy to `/data/banana/mp/pixelado-core-bananads`.
   - Set `BANANADS_LAN_GRACE_MS=500` default in `run-nds-mp`.
3. *(Optional interim test for Upgrade 3)*:
   - Cross-compile `hostapd` + `udhcpd` (or `dnsmasq`) + `iw` and stage in `/data/banana/mp/` with a hotspot script — works on the **stock kernel** because `rtw88_8821cs` already supports AP mode.

### Track B — Requires Custom BananaOS Kernel / Rootfs Image Rebuild (`make rgds` / `make rgds-plus` / `make universal`)
1. **Upgrade 3 (Native Wi-Fi AP / Hotspot Mode in Rootfs):**
   - Add `BR2_PACKAGE_HOSTAPD=y`, `BR2_PACKAGE_HOSTAPD_DRIVER_NL80211=y`, `BR2_PACKAGE_IW=y` (and optionally `BR2_PACKAGE_WPA_SUPPLICANT_AP_SUPPORT=y`) to `banana_rgds_defconfig`, `banana_rgds_plus_defconfig`, `banana_universal_defconfig`.
   - Add `CONFIG_UDHCPD=y` to `buildroot/board/rgds/busybox.fragment` (or `BR2_PACKAGE_DNSMASQ=y` in defconfigs).
   - Add native hotspot helper script (e.g., `/usr/libexec/banana/mp-hotspot`) + `banana-ui` toggle in `settings_mp.cpp`.
2. **Upgrade 4 (USB-C Networking `g_ether` / `cdc_ether` in Kernel):**
   - Enable `CONFIG_USB_ETH=m` (and/or `CONFIG_USB_CONFIGFS=y` + `CONFIG_USB_CONFIGFS_ECM=y`) in `buildroot/board/rgds/linux-banana-otg.fragment`.
   - Optionally wire `phy-supply = <&otg_switch>;` on `&usb2phy0_otg` in both DTS files for bare C-to-C VBUS hardware testing.
   - Add USB link helper script (e.g., `/usr/libexec/banana/mp-usb`) assigning `10.42.1.1/24` (Host) / `10.42.1.2/24` (Client) + `banana-ui` toggle in `settings_mp.cpp`.

---

## 6. Open Decisions for Approval Before Phase 2

Please confirm your preferences so we can proceed cleanly into Phase 2:

1. **Scope & Order:** Do you want to execute **Track A first** (Items 1 & 2: patch + rebuild `pixelado-core-bananads` and `run-nds-mp` for immediate SSH testing), followed by **Track B** (Items 3 & 4: Buildroot/kernel config changes + helper scripts + `banana-ui` toggles), or apply all 4 sets of code/config changes together?
2. **Wi-Fi AP Stack (Item 3):** Prefer **`hostapd` + BusyBox `udhcpd` + `iw`** (recommended for full WMM AC_VO / `ap_isolate=0` control and tiny DHCP footprint), **`wpa_supplicant` (`AP_SUPPORT`) + `udhcpd`**, or **`hostapd` + `dnsmasq`**? Also: should we cross-compile an SSH-testable `/data/banana/mp/` staging bundle for AP mode in addition to updating Buildroot defconfigs?
3. **Waiting-Peer Menu Overlay (Item 2):** While patching `pixelado-cores`, should we also implement a minimal `"Paused — waiting for <player>..."` screen in `menu.c`'s `bmenu_wait()` so standalone BananaOS users see why the game paused when the other handheld opens its menu?
4. **USB-C DTS VBUS Change (Item 4):** Enable `CONFIG_USB_ETH=m` + `CONFIG_USB_CONFIGFS_ECM=y` in `linux-banana-otg.fragment` only (safe with OTG adapter + A-to-C cable), or also add `phy-supply = <&otg_switch>;` to `&usb2phy0_otg` in the DTS to test bare passive C-to-C VBUS switching on hardware?
