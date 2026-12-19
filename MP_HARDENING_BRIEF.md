# DS Multiplayer Hardening & Transport Audit

## Context
Native DS multiplayer (`run-nds-mp`, `settings_mp.cpp`, `pixelado-core-bananads`) is built and staged in `BananaLinux` (branch `nds-multiplayer`). Stock single-player DS launching remains untouched.

We own the full `BananaLinux` Buildroot/kernel source, so if stock rootfs or kernel configs are missing required packages/drivers, we are willing to modify Buildroot/kernel configs and build a custom BananaOS image—provided the hardware and Device Tree support it.

## Phase 1: Read-Only Audit (STOP before editing any code)
Inspect `pixelado-cores` and `BananaLinux` and write findings to `MP_HARDENING_PLAN.md`:

1. **Fast-Forward Lockout:**
   - Check how `pixelado-core-bananads` binds/triggers fast-forward.
   - Determine whether `run-nds-mp` can disable it purely via env/config, or if `pixelado-cores` should be patched to hard-ignore fast-forward whenever `wifi.local != off`.

2. **Menu Sync & ENet Timeouts:**
   - Inspect `patches/bananads/` and `patches/melonds/` for `Cmd_Hold` / `Cmd_HoldState` and `enet_peer_timeout` (or `ENET_PEER_TIMEOUT_*`).
   - Identify why opening the in-game menu triggers a disconnect and what timeout/hold changes keep both peers cleanly paused and tolerant of brief Wi-Fi jitter.

3. **Routerless Car / Hotspot Mode (Wi-Fi AP):**
   - Check `BananaLinux` Buildroot defconfig, rootfs, and Wi-Fi driver for `hostapd`, `dnsmasq`, `udhcpd`, and `wpa_supplicant` AP mode (`mode=2`).
   - State whether this works on stock rootfs via `/data/banana/mp/` scripts or which Buildroot packages must be enabled.

4. **USB-C to USB-C Networking (`g_ether` / `cdc_ether`):**
   - Check the handheld's Device Tree (`.dts`/`.dtsi`) in `BananaLinux` for the USB-C controller's `dr_mode` (`otg`, `host`, or `peripheral`) and VBUS/role-switch support.
   - Check the kernel config for `CONFIG_USB_ETH`, `CONFIG_USB_CONFIGFS_ECM`, and `CONFIG_USB_NET_CDCETHER`.
   - Give a clear verdict on whether USB-C to USB-C is physically supported on this hardware and what kernel/Buildroot flags are needed.

## Deliverable
Summarize what can be deployed immediately over SSH vs. what requires a custom BananaOS kernel/rootfs rebuild in `MP_HARDENING_PLAN.md`, then STOP for approval.
