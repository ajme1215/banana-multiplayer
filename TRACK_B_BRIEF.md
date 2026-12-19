# Track B: Custom BananaOS Image (Native Hotspot + USB-C Direct)

## Current State (Track A Verified on Hardware)
- `pixelado-cores`: Fast-forward lockout (`0009`), ENet timeout/menu-sync hardening (`0015`), and `bmenu_wait()` overlay are built and verified.
- `BananaLinux`: `run-nds-mp`, `mp-hotspot` (with `hostapd` + `udhcpd` + automatic Wi-Fi rollback + 9s join timeout), `mp-usb`, and the selectable Transport UI (`settings_mp.cpp`) are verified on hardware—routerless Car Hotspot multiplayer works live.

## Track B Objectives
Bake Track A natively into the BananaOS Buildroot image and enable USB-C Direct (`g_ether` / `cdc_ether`):

1. **Rootfs Packages (`BananaLinux/buildroot/`):**
   - Enable `BR2_PACKAGE_HOSTAPD=y`, `BR2_PACKAGE_HOSTAPD_DRIVER_NL80211=y`, and `BR2_PACKAGE_IW=y` across all 3 `banana_rgds*_defconfig` files.
   - Enable `CONFIG_UDHCPD=y` (plus `CONFIG_FEATURE_UDHCPD_WRITE_LEASES_EARLY=y` and `CONFIG_FEATURE_UDHCPD_BASE_IP_ON_MAC=y`) in `board/rgds/busybox.fragment`.
   - Ensure our patched `pixelado-core-bananads`, `banana-ui`, `run-nds-mp`, `mp-hotspot`, and `mp-usb` are included in the rootfs build (no `/data/banana/mp/` bind-mount needed after flashing).

2. **Kernel Gadget Ethernet (`board/rgds/linux-banana-otg.fragment`):**
   - Enable `CONFIG_USB_ETH=m`, `CONFIG_USB_CONFIGFS=y`, `CONFIG_USB_CONFIGFS_ECM=y`, and `CONFIG_USB_F_ECM=m` so USB-C Guest mode works natively.

3. **Device Tree VBUS Support (`board/rgds/dts/`):**
   - Add `phy-supply = <&otg_switch>;` to `&usb2phy0_otg` in both `rk3568-anbernic-rg-ds.dts` and `rk3568-anbernic-rg-ds-plus.dts` for bare USB-C to USB-C links (guarded by `mp-usb` Host/Guest separation).

4. **Build & Verify:**
   - Apply the config/DTS edits, verify `git diff` is clean and free of local paths/IPs, and build the custom BananaOS image/update artifacts into `dist/`.

## Queued for Later Polish (Do NOT implement in Track B)
- **AP Connecting Loading Screen:** While `mp-hotspot host-up` / `join-up` runs, display a modal loading wheel + status message and lock out face buttons so kids don't mash inputs while waiting for the hotspot to link.
