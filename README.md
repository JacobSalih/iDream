<p align="center">
  <img src="docs/icon.png" width="120" height="120" alt="iDream">
</p>

<h1 align="center">iDream</h1>

<p align="center">Run 3D macOS apps and games on iPad &amp; iPhone with direct Metal GPU acceleration, system library translation, and lightweight background service shims</p>
<p align="center">Native Apple Silicon graphics performance and desktop macOS compatibility on iOS &amp; iPadOS — with portable USB-C external SSD plug-and-play.</p>

<p align="center">
  <a href="#installation--download">Download / Install</a>
  ·
  <a href="#portable-macos-on-external-usb-c-ssd">External SSD Guide</a>
  ·
  <a href="#upgrading-over-legacy-henge--esign-signing-guide">Upgrade &amp; ESign Signing</a>
  ·
  <a href="docs/architecture.md">Architecture</a>
  ·
  <a href="https://github.com/jacobsalih/idream/releases">Releases</a>
</p>

<p align="center">
  <a href="https://github.com/jacobsalih/idream/releases"><img src="https://img.shields.io/github/downloads/jacobsalih/idream/total?style=flat-square&color=2E6BFF&labelColor=111111" alt="Downloads"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/jacobsalih/idream?style=flat-square&color=2E6BFF&labelColor=111111" alt="GPL-3.0-or-later"></a>
</p>

---

**iDream** is built to run 3D macOS applications and games on iOS and iPadOS without the heavy overhead of emulating an entire operating system. Through direct **Metal GPU translation**, userland ABI and syscall bridging, native macOS system libraries (`dylibs` and frameworks), and lightweight background service shims, it unlocks desktop-class graphics and software execution right on your iPad or iPhone.

When a full desktop workspace is needed, iDream also includes computer-free macOS installation directly from Apple's CDN, **Mac hardware identity spoofing**, **dynamic virtual SSD expansion**, **portable external USB-C SSD plug-and-play**, **cross-device hardware auto-adaptation**, and **Sill multi-touch trackpad and gesture controls**.

---

## Screenshots

| macOS 27 Running on iPad (M5 Spoof) | RAM, CPU & Hardware Identity Config |
| :---: | :---: |
| ![macOS 27 Running](Screenshots/IMG_0939.png) | ![VM Hardware Config](Screenshots/IMG_0941.png) |

| Serial / MLB Generator & SSD Expansion | Max Memory & GetMoreRam Unlock |
| :---: | :---: |
| ![SSD Resize & Serial](Screenshots/IMG_0942.png) | ![Max Memory Unlock](Screenshots/IMG_0943.png) |

| Built-in StikJIT & Trackpad Modes | 120Hz & Engine Performance Tuning |
| :---: | :---: |
| ![JIT & Trackpad](Screenshots/IMG_0945.png) | ![Engine Tuning](Screenshots/IMG_0946.png) |

| Standalone Mac App Mode (Experimental) | Apple Account (iCloud) & Family Sharing |
| :---: | :---: |
| ![Standalone Mac App](Screenshots/IMG_0947.png) | ![Apple Account & Family Sharing](Screenshots/IMG_1003.png) |

---

## Core Features

### Mac Hardware Identity Spoofing & Virtual SSD Expansion

- **Apple Silicon Hardware Identity Spoofing**:
  - Choose from built-in presets (**MacBook Air 13" M5**, **MacBook Air 15" M5**, **MacBook Pro 14" M5**) or customize `Model ID`, `Board ID`, `Processor / Chip`, `Serial Number`, `Board Serial (MLB)`, and `Ethernet MAC (en0)` while keeping your `ECID` boot signature intact.
  - Identifiers are injected into the guest Device Tree and configuration region at boot, reporting authentic Apple Silicon hardware details in **About This Mac** and **System Information**.
- **Dynamic Virtual SSD Expansion (Up to 512 GB)**:
  - Expand your VM's `disk.img` up to **512 GB** directly from the VM settings screen while powered off, complete with a one-tap copy button for `sudo diskutil apfs resizeContainer disk0s2 0` to claim the new space inside macOS.

### Automatic Max Memory Unlock (GetMoreRam / iRAM+ Integration) & Per-VM RAM / CPU Tuning

- **Automatic startup check & background max-memory unlock (zero manual steps)**:
  - Integrates Apple Developer Services capability provisioning inspired by `StosSign`, `GetMoreRam`, and `iRAM+`: if signed with a full-entitlement or high-memory certificate, **iDream launches with maximum available memory immediately** without popping up any login or setup dialogs.
  - When sideloaded via SideStore / AltStore with a free Apple ID where `INCREASED_MEMORY_LIMIT` is not yet registered on your account: simply sign in with your Apple ID or import your SideStore `.json` account file once from the home prompt (or **Settings › Memory Quota**). iDream **automatically detects your current Bundle ID and enables the entitlement** (paid developer teams also request `EXTENDED_VIRTUAL_ADDRESSING`, falling back automatically to `INCREASED_MEMORY_LIMIT` if unsupported), then lets you jump straight to **SideStore / AltStore** for a single Refresh to make it permanent. Subsequent launches and reinstalls verify and maintain it automatically in the background.
- **No-Footprint Kernel Allocation Optimization**:
  - Once the JIT debugger attaches, virtual Mac memory uses iOS kernel `mach_memory_entry_ownership(..., LEDGER_NO_FOOTPRINT)` to bypass per-app memory quota accounting, fixing duplicate JIT cache deductions and removing local free-storage bottlenecks on no-footprint virtual RAM (allowing 12 GB+ guest RAM on 16 GB devices).
- **Per-VM RAM & CPU Core Adjustment When Powered Off**:
  - Inside any Mac's **Settings** page (including portable Macs stored on an external SSD), whenever the VM is powered off you can adjust **RAM capacity** (from 4 GB up to 12 GB+ / `Allocate All Physical RAM`) and **dedicated CPU core count (up to 8 cores)**. Changes save immediately, clear stale Instant Resume snapshots, and apply cleanly on the next boot.

### Portable macOS on External USB-C SSD

Install a complete macOS virtual machine onto an external USB-C SSD, plug it into any other iPad running iDream, and boot directly (**no need to copy or move a 64 GB disk image onto local iPad storage**).

iDream offers three installation storage modes in the **Install** tab:

| Mode | Installer / Temp Files Location | Final VM Storage Location | Best For |
| --- | --- | --- | --- |
| **Local Storage (Default)** | This iPad / iPhone | This iPad / iPhone | Devices with plenty of free internal storage (≥ 43 GB) |
| **External Install → Save Locally** | External USB-C SSD (`HengeInstall/`, auto-cleaned after install) | This iPad / iPhone | Devices with tight internal storage (e.g., 64 GB iPad); unplug SSD once finished |
| **Full External SSD (Portable Mode)** | External USB-C SSD (`HengeInstall/`, auto-cleaned after install) | External USB-C SSD (`HengeMachines/<UUID>/`) | **True portability**: uses almost zero local iPad space; plug into another iPad and boot via *"Open Portable Mac from External Drive…"* |

- **Two-Way Migration Between Local & External Storage**: From any Mac's **Settings** page, move a VM to an external SSD or back to local iPad storage at any time using a safe copy-to-`.moving` and `disk.img` verification workflow before switching paths.
- **Filesystem Recommendations (APFS vs. exFAT)**:
  - **APFS (Recommended)**: Supports sparse files—a 64 GB virtual disk only consumes actual written blocks (~20–25 GB on a fresh install) and creates instantaneously.
  - **exFAT**: Does not support sparse files, pre-allocating the full 64 GB upfront (taking several minutes), though both APFS and exFAT work seamlessly across devices (read-only NTFS is not supported).
- **Local Buffer Protection**: The runtime `ram.tmp` memory buffer is always placed on the iPad's high-speed internal APFS storage (`Application Support/Machines/ram.tmp`), avoiding wear and slowdowns on external USB-C flash drives.

### Cross-Device Hardware Auto-Adaptation

When plugging an external SSD into iPads of different generations or RAM capacities, enabling **Portable SSD Auto-Adaptation** (on by default for external Macs) preserves the exact same macOS system identity, ECID, and user data while automatically adapting on boot to the host device:

- **Safe RAM Cap**: Automatically applies a host-safe memory ceiling based on physical device RAM (e.g., 16 GB host → 8 GB VM, 12 GB → 6 GB, 8 GB → 4 GB, 6 GB → 3 GB, 4 GB → 2 GB) to prevent out-of-memory crashes.
- **Safe CPU Core Cap**: Automatically clamps active cores to a safe limit for the host chip.
- **Aspect Ratio & Refresh Rate**: Automatically matches the current iPad's native aspect ratio (no black bars) and Retina scaling, capping refresh rate at 60 Hz on non-ProMotion displays.

### Safe Eject & Whitelist-Only SSD Wipe

To keep personal files on your external SSD completely safe, iDream provides two separate controls (available in **Settings**, **Install**, and individual Mac settings):

1. **Safe Eject SSD (Preserves All Data)**
   - Verifies that no macOS session or disk move/export/install task is currently running.
   - Releases iPadOS `Security-Scoped Bookmark` sandbox permissions and clears mount records.
   - **Never deletes** macOS disk images or any personal files on the drive—replug into the same or another iPad at any time to resume.
   - If multiple VMs are mounted from the same drive, ejecting the last active VM automatically releases the sandbox lock for the entire SSD.
2. **Erase iDream / Henge Data on SSD (Strict Whitelist)**
   - Calculates total space to be freed along with the exact count of VMs and `HengeInstall/` temp folders before asking for confirmation.
   - Deletes **only** known VM files (`disk.img`, `disk.img.hvsparse`, `AVPBooter.vmapple2.bin`, `auxiliary.bin`, `machine.json`, `installed`, `.installing`, `preview.jpg`, `resume.hsnap`, `resume.hsnap.part`, `restore/`) and `HengeInstall/`.
   - **Never touches the volume root or any unrelated folders/personal files on the SSD**.

### Interface, Sill Controls, Standalone Mac Apps & Engine Tuning

- **Full English Localization**: Covers the home screen, installation flow, hardware/storage settings, VM details, Instant Resume, standalone Mac app launching (experimental), the built-in JIT wizard & on-device pairing (iOS / iPadOS 27), and system permission prompts.
- **Sill Touch Gestures & Floating Adjustable Keyboard**:
  - Top capsule toolbar: **four-finger tap** or **four-finger long-press** toggles toolbar visibility.
  - Built-in dual-mode toggle inside the capsule bar:
    - **Sill Multi-Touch Trackpad Mode**: Native Magic Trackpad 2 two-finger scroll/zoom, **macOS Three-Finger Drag**, single-finger tap to left-click, and two-finger tap to right-click.
    - **Sill Direct Gesture Touch Mode**: Uses a dedicated USB absolute-coordinate pointer device for 1:1 full-screen touch—tap directly where you touch, long-press for right-click, long-press and drag 1:1 under your finger, smooth one- or two-finger scrolling, and two-finger tap right-click.
  - **Floating Resizable Keyboard**: Opens without shrinking or reflowing the macOS display; drag the top handle to reposition (double-tap to reset), drag the bottom-right corner handle or tap `A-` / `A+` (or pinch) to resize, and collapse anytime, complete with full SF Symbols modifier keys and inverted-T arrow keys.
- **120 Hz & Performance Engine Tuning**: Configure display refresh rate (**30 Hz / 60 Hz / 120 Hz**), JIT code cache size (up to **1.5 GB+**), **Boost Virtual CPU Scheduling Priority**, **Faster Virtual Disk Writes**, **Faster Idle Wakeup**, **Superblocks Translation Optimization**, and **Compact JIT Metadata** directly in **Settings**.
- **Standalone Mac App Mode (Experimental)**: Import `.dmg` or `.app` bundles from the Files app to run supported macOS command-line tools and windowed applications directly via iDream's userland translation layer without booting a full VM.
- **Clipboard & Shared Folder**: Run the auto-typed setup command (`curl -s http://10.0.2.4/.henge/install | sh`) in macOS Terminal and press Return to link **Files › iDream / Henge › Shared** to the `Henge` folder in your Mac home directory. Text copied in macOS syncs to the iPad clipboard automatically, and tapping the third button (Paste) in the top capsule toolbar types iPad clipboard text directly at the Mac cursor.
- **External Display Support**: Connecting a USB-C / HDMI monitor automatically switches to dual-screen mode—rendering macOS on the external display while keeping trackpad and keyboard controls on the iPad.

---

## Installation & Download

Download the latest `.ipa` from the [**Releases page**](https://github.com/jacobsalih/idream/releases/latest) (or trigger a build in the **Actions** tab).

### System Requirements

- **OS Version**: iOS / iPadOS 17.0 or later (built-in StikJIT helper and computer-free on-device pairing require iOS / iPadOS 26 / 27+).
- **Chip**: Apple A14, M1, or newer.
- **JIT Access (Required)**: Supports **Built-in StikJIT** (iOS 26+ with LocalDevVPN), **StikDebug**, **TrollStore** (iOS 14.0–17.0), or **Jailbreak (Dopamine)**.
- **Storage**: ~**43 GB** free space recommended for local installation (using macOS Sequoia as reference: ~16 GB installer image auto-deletes after setup, leaving a ~24–26 GB VM); use *"External Install → Save Locally"* or *"Full External SSD"* to drastically cut local storage requirements.

---

## Upgrading Over Legacy Henge & ESign Signing Guide

To allow existing Henge / iPac users to **upgrade seamlessly without losing installed macOS virtual machines**, iDream preserves the compatible Bundle ID (`com.henge.app`), `UserDefaults` keys, and `machines.json` schema (all new fields are optional and backward-compatible).

### 1. Can I install directly over an existing version without losing my Mac data?

- **Yes, as long as both conditions below are met:**
  1. **Do NOT uninstall the old app first**: Deleting an iOS app wipes its sandbox (`Application Support/Machines` and `Documents/`), including all local VMs (VMs stored on an external SSD are unaffected).
  2. **Sign with the same signing method / developer certificate (same Team ID + `com.henge.app`)**.
- If you previously signed with AltStore, SideStore, or your personal Apple ID, overwrite-install using the same Apple ID and tool—all VMs, settings, and caches remain intact.

### 2. Can I sign with ESign? Are there any compatibility issues?

**Yes, you can sign and install with ESign**, provided you follow these four requirements:

1. **Certificate must include `get-task-allow` (Development Certificate)**:
   - Running a macOS VM on iOS / iPadOS requires attaching a debugger for **JIT**. Standard enterprise certificates or Ad-Hoc Distribution profiles lacking `get-task-allow` **cannot** attach StikDebug or built-in StikJIT.
   - **Fix**: Use a Development `.p12` + `.mobileprovision` pair and ensure ESign preserves/injects `get-task-allow`.
2. **Keep the App Extension (`PlugIns/HengeJITHelper.appex`)**:
   - When importing and signing in ESign, **do NOT enable "Remove all PlugIns / Extensions"**, or built-in computer-free StikJIT will fail and fall back to external StikDebug.
3. **Bundle ID & Overwriting Existing Data**:
   - Keep the default Bundle ID `com.henge.app`. However, if your existing install was signed by a different Team ID (e.g., personal free SideStore cert) and you switch to a different ESign cert, **iOS blocks cross-Team-ID overwrites**. In that case, move your VM to an external SSD or export it out of `Documents/Exports/` first, then import it back after installing the newly signed build.
4. **Memory Entitlements (`increased-memory-limit` / `extended-virtual-addressing`)**:
   - If your provisioning profile does not authorize `com.apple.developer.kernel.increased-memory-limit` and `com.apple.developer.kernel.extended-virtual-addressing`, ESign will strip them during signing.
   - **Impact**: The app **still launches and runs**, automatically falling back to local APFS file-backed memory mapping (`ram.tmp`) when needed (slightly slower than builds holding full memory entitlements).

---

## Quick Usage Guides

### Enabling JIT Acceleration (Computer-Free or with StikDebug)

- **iOS / iPadOS 26+ (Built-in StikJIT)**: Open the **Setup JIT** wizard, choose on-device pairing (iOS 27+) or import a `pairingFile.plist`, turn on **LocalDevVPN** from the App Store, and tap **Check Environment** → **Enable JIT**.
- **Using StikDebug**: Launch JIT from the **Enable JIT** button inside iDream so it passes the custom debugger script automatically, rather than launching directly from StikDebug's app list.
- **TrollStore / Dopamine**: Supported natively on iOS 14–17.0 or jailbroken setups with no VPN required.

### Sharing Clipboard & Files Between iPad and Virtual macOS

1. Boot your virtual Mac, open **Terminal**, and ensure the macOS input source is set to **English (ABC)**.
2. Open iDream's top capsule toolbar **Info (i) › Clipboard & Folder Sharing › Auto-Type Setup Command**, switch back to macOS Terminal, press **Return**, and allow Local Network access if prompted.
3. Once configured:
   - iPad's **Files › iDream (or Henge) › Shared** maps directly to `~/Henge` inside macOS.
   - Plain text copied inside macOS syncs automatically to the iPad clipboard; text copied on iPad can be pasted directly at the Mac cursor using the third button (**Paste**) in the top capsule bar.

---

## Building from Source

Requires **Xcode (iOS 27 SDK / Xcode 27+ recommended)** and `xcodegen`. Third-party engine dependencies (`StikJIT`, `libslirp`, `glib`, `rppairing`, etc.) are sourced from [Husk](https://github.com/Leviidev/Husk) (default path `~/Documents/Coding/Husk`, overridable via `HUSK=/path/to/Husk`):

```bash
ios/scripts/fetch_deps.sh
tools/build_ios_restore.sh
make ios-lib
HENGE_IPA_OUT=./iDream.ipa ios/scripts/package_ipa.sh
```

- When signing with a free personal Apple Team account, pass `HENGE_ENTITLEMENTS=Henge/Henge.personal.entitlements`.
- Automated CI builds are also configured in `.github/workflows/build-henge.yml`.

---

## Known Limitations

- After shutting down or restarting a virtual Mac, completely swipe-close iDream from the iOS App Switcher before booting another VM so iOS can reserve a fresh single-session JIT memory region.
- iPadOS intercepts certain system-wide keyboard shortcuts (such as `⌘ + Tab`).
- Due to dynamic binary translation overhead, performance is lower than native Apple Silicon hardware.

---

## License & Copyright

Released under the **GNU General Public License v3.0 or later ([GPL-3.0-or-later](LICENSE))**, derived from [`Leviidev/Henge`](https://github.com/Leviidev/Henge), [`BlkDev9/Henge`](https://github.com/BlkDev9/Henge), and [`iancheng64-cmd/ipac`](https://github.com/iancheng64-cmd/ipac). Because compiled binaries link `usbmuxd` and GPL components from `Husk`, distributed builds are also governed by the GPL; see [docs/licensing.md](docs/licensing.md) for details. Built-in high-memory entitlement provisioning references [`hugeBlack/GetMoreRam`](https://github.com/hugeBlack/GetMoreRam) and [`NexSideloading/iRAM-Plus`](https://github.com/NexSideloading/iRAM-Plus), utilizing the [`stossy11/StosSign`](https://github.com/stossy11/StosSign) SwiftPM package.

**Apple Copyright Notice**: Neither this repository nor any compiled `.ipa` releases contain any Apple macOS operating system images or boot firmware (`AVPBooter.vmapple2.bin`); all required system files are downloaded directly from Apple's official CDN by the user's device during installation.


**Attribution & UI Legal Notice (GPL-3.0 Sections 5(d) & 7):** Any redistribution, fork, or derivative work incorporating code from this repository must preserve clear attribution to **iDream** by **Jacob Salih** (https://github.com/JacobSalih/iDream) both in source/documentation and within the application's interactive user interface (Settings/About) alongside upstream Henge credits.
