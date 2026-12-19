<p align="center">
  <img src="docs/icon.png?v=2" width="120" height="120" alt="iDream">
</p>

<h1 align="center">iDream</h1>

<p align="center">Full ARM64 macOS emulation and native 3D macOS apps &amp; games on iPad &amp; iPhone — with direct Metal GPU translation, working Apple services, Xcode self-hosting, and portable USB-C SSD plug-and-play.</p>
<p align="center">Built to turn Apple Silicon iPads and iPhones into a real, standalone desktop environment — no Mac required.</p>

<p align="center">
  <a href="#vision-and-goal">Vision &amp; Goal</a>
  ·
  <a href="#installation--download">Download / Source</a>
  ·
  <a href="https://discord.gg/44CpTU2GE5">Discord</a>
  ·
  <a href="#screenshots--demo-video">Screenshots &amp; Video</a>
  ·
  <a href="#portable-macos-on-external-usb-c-ssd">External SSD Guide</a>
  ·
  <a href="#upgrading--esign-signing-guide">Upgrade &amp; ESign</a>
  ·
  <a href="#support--donations">Donate</a>
</p>

<p align="center">
  <a href="https://github.com/JacobSalih/iDream/releases"><img src="https://img.shields.io/github/downloads/JacobSalih/iDream/total?style=flat-square&color=2E6BFF&labelColor=111111" alt="Downloads"></a>
  <a href="https://discord.gg/44CpTU2GE5"><img src="https://img.shields.io/badge/Discord-Join_Server-2E6BFF?style=flat-square&labelColor=111111&logo=discord&logoColor=white" alt="Discord"></a>
  <a href="https://raw.githubusercontent.com/JacobSalih/iDream/main/source.json"><img src="https://img.shields.io/badge/AltStore%20%7C%20SideStore%20%7C%20LiveContainer-Source-2E6BFF?style=flat-square&labelColor=111111" alt="Sideloading Source"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/JacobSalih/iDream?style=flat-square&color=2E6BFF&labelColor=111111" alt="GPL-3.0-or-later"></a>
</p>

<p align="center">
  <strong>AltStore / SideStore / LiveContainer Source:</strong><br>
  <code>https://raw.githubusercontent.com/JacobSalih/iDream/main/source.json</code>
</p>

---

## Vision and Goal

**iDream** is an open-source **ARM64 macOS emulator and native Mac app runner** for iOS and iPadOS, built with one clear goal: **unlocking the full potential of modern Apple Silicon so an iPad or iPhone can function as a real, standalone Mac workstation and gaming machine.**

Mobile hardware already packs desktop-class silicon, unified memory, and Metal GPUs — yet it remains boxed in by software limits. iDream exists to break through that barrier without requiring a Mac on your desk, paid cloud VMs, or complicated multi-app setups:

- **One self-contained workflow:** Install macOS straight from Apple's servers, sign into your **Apple ID**, sync **iCloud Drive**, install apps from the **Mac App Store** and **Steam**, code and compile IPAs (including `iDream.ipa` itself) inside **Xcode**, and move your entire Mac between devices on an external USB-C SSD.
- **Reliability and real daily usability:** Unlocked hardware ceilings, automatic memory-entitlement provisioning, built-in computer-free JIT, visible VM storage in the Files app, and clean diagnostics instead of brittle workarounds.
- **Native performance where it counts:** Pushing past the ceiling of full VM emulation by running compatible ARM64 macOS apps and 3D games directly through userland ABI translation and **direct Metal GPU acceleration**.

### Two Execution Modes

1. **Full Desktop macOS Emulation**: Computer-free macOS installation directly from Apple's CDN via high-speed JIT CPU emulation / dynamic binary translation, featuring realistic Mac hardware identity spoofing (**iCloud, Family Sharing, Mac App Store, iMessage/FaceTime, and Steam**), full **Xcode** support (compiling apps and running device simulators), up to **16 GB RAM** and **8 CPU cores**, **dynamic virtual SSD expansion**, **portable external USB-C SSD plug-and-play**, **camera/microphone passthrough**, **mDNS local network discovery**, and **Sill multi-touch trackpad and gesture controls**.
2. **Standalone Mac App Mode (Experimental)**: Launch supported `.app` bundles and `.dmg` installers directly on top of macOS system daemons, userland ABI/syscall translation, and direct **Metal GPU bridging** without booting the full macOS desktop — drastically lowering device overhead and boosting FPS for demanding apps and 3D games.

---

## Screenshots & Demo Video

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

| 6-Core / 6 GB RAM Test: iCloud, App Store, Apple TV & Steam Running Together |
| :---: |
| ![6 Cores 6GB RAM Ecosystem Test](Screenshots/IMG_1010.png) |

| Xcode Running with 12 GB RAM: App Compilation & Device Simulators |
| :---: |
| ![Xcode 12GB RAM & Simulators](Screenshots/IMG_1029.png) |

### Demo Video: Cyberpunk 2077 via Steam → Native Metal

Downloading **Cyberpunk 2077** through Steam inside emulated macOS, moving it over the shared folder, and launching it natively on Metal directly on iPad.

[<video src="https://github.com/user-attachments/assets/4af28b55-b843-4bf4-91ab-755af2832d32" controls width="100%"></video>](https://github.com/user-attachments/assets/4af28b55-b843-4bf4-91ab-755af2832d32)

#### Cyberpunk 2077 Native Metal Benchmarks (iPad Pro M5)

Tested at `1652×1238`, `High` textures, 10-core CPU, 8 GB RAM allocated, and 1 GB JIT cache (all native macOS features working):

| Mode | Settings | Avg FPS |
| --- | --- | --- |
| **Raster + Frame Gen** | RT off, MetalFX Quality, MetalFX Frame Interpolator | **65 FPS** |
| **RT Reflections + Frame Gen** | RT reflections, MetalFX Quality, MetalFX Frame Interpolator | **45 FPS** |
| **Path Tracing** | Path Tracing, MetalFX Quality, MetalFX Denoising Upscaler, MetalFX Frame Interpolator | **~20 FPS** (19.88 avg / 16.07 min / 24.38 max) |

*(Launching a Mac App immediately after closing the VM without restarting iDream can cause minor audio artifacts, which disappear completely after a fresh restart.)*

---

## Core Features

### Native Metal Apps, Adaptive Resources & Built-In Tools

- **Shared-Folder Auto-Detection, Launch Profiles & Resolution Picker (Mac Apps)**: Apps and games downloaded inside emulated macOS (such as from Steam) and placed in the shared folder automatically appear in **Mac Apps**, complete with launch profile configuration and a resolution picker (with stepper fixes).
- **Adaptive CPU Cores & Adaptive RAM**: Dynamically scales virtual core count and memory allocation based on workload and host device capabilities.
- **Gamepad Passthrough**: Direct game controller support inside iDream.
- **Built-In Archive Extractor**: Unpack archives directly inside the app without external tools.
- **macOS 27.3, Flexible IPSW Handling & Two-Way Portability**: Direct **macOS 27.3** downloads, fixed macOS 27.2 IPSW validation and download loops (`BuildManifest.plist` limit raised to 128 MiB with `HTTP 416` recovery), in-app or drop-in `.ipsw` handling, and two-way `.ipsw` / `disk.img` transfers with other macOS virtualization setups including a real MacBook.
- **Higher JIT Pool & Apple ID / iCloud Drive Reliability**: Maximum JIT code cache raised to **1792 MB**, improved Apple ID / iCloud Drive patch stability across devices and images, and a fixed cache-reset command that continues cleaning `~/Library/Caches` even when protected system files cannot be removed.
- **Rebuilt `~/iDream` WebDAV Share & `v2` Agent**: Moved agent endpoints to `/.idream/`, fixed `HEAD` directory responses (`200 OK`), added legacy `~/Henge` agent detection (**Update Required** with an **Auto-Type Update Command** button), faster mount retries after granting Local Network access, `~/Library/Logs/henge-agent.log` diagnostics, and a safer game-packing Terminal command that refuses to write to the local VM disk when the share is unmounted.
- **Frosted-Glass App Icon**: Supports Liquid Glass, Dark Mode, and Tinted home screen appearances.

### Mac Hardware Identity Spoofing, Ecosystem Support & Virtual SSD Expansion

- **Apple Silicon Hardware Identity Spoofing & Store Compatibility**:
  - Choose from built-in presets (**MacBook Air 13" M5**, **MacBook Air 15" M5**, **MacBook Pro 14" M5**) or manually enter custom/real Mac values for `Model ID`, `Board ID`, `Product Name`, `Processor / Chip`, `Serial Number`, `Board Serial (MLB)`, and `Ethernet MAC (en0)` while keeping your `ECID` boot signature intact.
  - Identifiers are injected into the guest Device Tree and configuration region at boot, reporting authentic Apple Silicon details in **About This Mac** and **System Information** and enabling full **iCloud (including Family Sharing)**, **Mac App Store**, **iMessage / FaceTime**, and **Steam** support inside the emulated macOS environment.
- **Dynamic Virtual SSD Expansion (Up to 512 GB) & Re-Hashing**:
  - Expand your existing machine's `disk.img` up to **512 GB** directly from the machine settings screen while powered off without reinstalling macOS from scratch, complete with a one-tap copy button for `sudo diskutil apfs resizeContainer disk0s2 0` and built-in **virtual SSD re-hashing** after resizing.

### Automatic Max Memory Unlock (GetMoreRam / iRAM+), LiveContainer JIT Fix & Per-Machine Tuning

- **Automatic startup check & background max-memory unlock (zero manual steps)**:
  - Integrates Apple Developer Services capability provisioning inspired by `StosSign`, `GetMoreRam`, and `iRAM+`: if signed with a full-entitlement or high-memory certificate, **iDream launches with maximum available memory immediately** without popping up any login or setup dialogs—no separate **GetMoreRam** or **StikDebug** apps needed for standalone installs (just **LocalDevVPN / WireGuard** + **iDream**).
  - When sideloaded via SideStore / AltStore with a free Apple ID where `INCREASED_MEMORY_LIMIT` is not yet registered on your account: simply sign in with your Apple ID or import your SideStore `.json` account file once from the home prompt (or **Settings › Memory Quota**). iDream **automatically detects your current Bundle ID and enables the entitlement** (paid developer teams also request `EXTENDED_VIRTUAL_ADDRESSING`, falling back automatically to `INCREASED_MEMORY_LIMIT` if unsupported), then lets you jump straight to **SideStore / AltStore** for a single Refresh to make it permanent. Subsequent launches and reinstalls verify and maintain it automatically in the background.
- **Fixed StikDebug JIT Interception in LiveContainer**:
  - Built-in JIT does not work directly inside **LiveContainer**, so external **StikDebug** is still used when running inside a container. iDream fixes JIT interception so **LiveContainer** passes debugger attachment cleanly through to iDream.
- **No-Footprint Kernel Allocation Optimization**:
  - Once the JIT debugger attaches, emulated Mac memory uses iOS kernel `mach_memory_entry_ownership(..., LEDGER_NO_FOOTPRINT)` to bypass per-app memory quota accounting, fixing duplicate JIT cache deductions and removing local free-storage bottlenecks on no-footprint guest RAM (allowing up to **16 GB RAM** / 12 GB+ guest RAM on 16 GB devices).
- **Per-Machine RAM & CPU Core Adjustment When Powered Off**:
  - Inside any Mac's **Settings** page (including portable Macs stored on an external SSD), whenever the machine is powered off you can adjust **RAM capacity** (from 4 GB up to 16 GB / `Allocate All Physical RAM`) and **dedicated CPU core count (up to 8 cores)**. Changes save immediately, clear stale Instant Resume snapshots, and apply cleanly on the next boot.
- **Full Xcode Support (App Compilation & Device Simulators)**:
  - With high-memory configurations (such as **12 GB RAM** allocated), iDream can launch **Xcode**, compile applications directly on-device (including building `iDream.ipa` itself), and run device simulators inside the emulated macOS environment.

### Camera, Microphone, Resolution Selector, mDNS Networking & Maintenance Tools

- **Camera & Microphone Passthrough with Quality Selector**:
  - Full microphone and camera passthrough (including the front-facing camera for FaceTime and video calls) with a **camera resolution selector (`1080p`, `720p`, or `480p`)**.
- **Display Resolution Selector**:
  - Built-in screen resolution selector to match various iPad and iPhone aspect ratios cleanly.
- **Local Network & Device Discovery (mDNS / DNS-SD)**:
  - Since Wi-Fi cannot be enabled directly inside guest macOS, internet access routes through a virtual Ethernet interface. iDream implements **mDNS / DNS-SD (Bonjour) passthrough** over this virtual Ethernet bridge so macOS inside iDream can discover and communicate with all local devices connected to your router even with guest Wi-Fi off.
- **Built-In System Maintenance Commands**:
  - Quick one-tap maintenance actions built straight into the UI (no manual Terminal typing required):
    - **Reset / clear the iCloud cache** to resolve Apple ID sync hiccups.
    - **Stop and reset macOS automatic updates** to prevent unwanted background downloads.
    - **Cleanly re-hash the virtual SSD** after resizing an existing disk image.

### Portable macOS on External USB-C SSD

Install a complete macOS environment onto an external USB-C SSD, plug it into any other iPad running iDream, and boot directly (**no need to copy or move a 64 GB disk image onto local iPad storage**).

iDream offers three installation storage modes in the **Install** tab:

| Mode | Installer / Temp Files Location | Final Machine Storage Location | Best For |
| --- | --- | --- | --- |
| **Local Storage (Default)** | This iPad / iPhone | This iPad / iPhone | Devices with plenty of free internal storage (≥ 43 GB) |
| **External Install → Save Locally** | External USB-C SSD (`HengeInstall/`, auto-cleaned after install) | This iPad / iPhone | Devices with tight internal storage (e.g., 64 GB iPad); unplug SSD once finished |
| **Full External SSD (Portable Mode)** | External USB-C SSD (`HengeInstall/`, auto-cleaned after install) | External USB-C SSD (`HengeMachines/<UUID>/`) | **True portability**: uses almost zero local iPad space; plug into another iPad and boot via *"Open Portable Mac from External Drive…"* |

- **Two-Way Migration Between Local & External Storage**: From any Mac's **Settings** page, move a machine to an external SSD or back to local iPad storage at any time using a safe copy-to-`.moving` and `disk.img` verification workflow before switching paths.
- **Filesystem Recommendations (APFS vs. exFAT)**:
  - **APFS (Recommended)**: Supports sparse files—a 64 GB virtual disk only consumes actual written blocks (~20–25 GB on a fresh install) and creates instantaneously.
  - **exFAT**: Does not support sparse files, pre-allocating the full 64 GB upfront (taking several minutes), though both APFS and exFAT work seamlessly across devices (read-only NTFS is not supported).
- **Local Buffer Protection**: The runtime `ram.tmp` memory buffer is always placed on the iPad's high-speed internal APFS storage (`Application Support/Machines/ram.tmp`), avoiding wear and slowdowns on external USB-C flash drives.

### Cross-Device Hardware Auto-Adaptation

When plugging an external SSD into iPads of different generations or RAM capacities, enabling **Portable SSD Auto-Adaptation** (on by default for external Macs) preserves the exact same macOS system identity, ECID, and user data while automatically adapting on boot to the host device:

- **Safe RAM Cap**: Automatically applies a host-safe memory ceiling based on physical device RAM (e.g., 16 GB host → 8 GB guest, 12 GB → 6 GB, 8 GB → 4 GB, 6 GB → 3 GB, 4 GB → 2 GB) to prevent out-of-memory crashes.
- **Safe CPU Core Cap**: Automatically clamps active cores to a safe limit for the host chip.
- **Aspect Ratio & Refresh Rate**: Automatically matches the current iPad's native aspect ratio (no black bars) and Retina scaling, capping refresh rate at 60 Hz on non-ProMotion displays.

### Safe Eject & Whitelist-Only SSD Wipe

To keep personal files on your external SSD completely safe, iDream provides two separate controls (available in **Settings**, **Install**, and individual Mac settings):

1. **Safe Eject SSD (Preserves All Data)**
   - Verifies that no macOS session or disk move/export/install task is currently running.
   - Releases iPadOS `Security-Scoped Bookmark` sandbox permissions and clears mount records.
   - **Never deletes** macOS disk images or any personal files on the drive—replug into the same or another iPad at any time to resume.
   - If multiple Macs are mounted from the same drive, ejecting the last active machine automatically releases the sandbox lock for the entire SSD.
2. **Erase iDream Data on SSD (Strict Whitelist)**
   - Calculates total space to be freed along with the exact count of machines and `HengeInstall/` temp folders before asking for confirmation.
   - Deletes **only** known machine files (`disk.img`, `disk.img.hvsparse`, `AVPBooter.vmapple2.bin`, `auxiliary.bin`, `machine.json`, `installed`, `.installing`, `preview.jpg`, `resume.hsnap`, `resume.hsnap.part`, `restore/`) and `HengeInstall/`.
   - **Never touches the volume root or any unrelated folders/personal files on the SSD**.

### Interface, Sill Controls, Standalone Mac Apps & Engine Tuning

- **Full English Localization**: Covers the home screen, installation flow, hardware/storage settings, machine details, Instant Resume, standalone Mac app launching (experimental), the built-in JIT wizard & on-device pairing (iOS / iPadOS 27), and system permission prompts.
- **Sill Touch Gestures, Magic Keyboard & Floating Adjustable Keyboard**:
  - Top capsule toolbar: **four-finger tap** or **four-finger long-press** toggles toolbar visibility.
  - Built-in dual-mode toggle inside the capsule bar:
    - **Sill Multi-Touch Trackpad Mode**: Native Magic Trackpad 2 two-finger scroll/zoom, **macOS Three-Finger Drag**, single-finger tap to left-click, and two-finger tap to right-click—plus refined physical trackpad input and gestures on the **Magic Keyboard**.
    - **Sill Direct Gesture Touch Mode**: Uses a dedicated USB absolute-coordinate pointer device for 1:1 full-screen touch—tap directly where you touch, long-press for right-click, long-press and drag 1:1 under your finger, smooth one- or two-finger scrolling, and two-finger tap right-click.
  - **Floating Resizable Keyboard**: Opens without shrinking or reflowing the macOS display; drag the top handle to reposition (double-tap to reset), drag the bottom-right corner handle or tap `A-` / `A+` (or pinch) to resize, and collapse anytime, complete with full SF Symbols modifier keys, inverted-T arrow keys, and improved layout responsiveness.
- **120 Hz & Performance Engine Tuning**: Configure display refresh rate (**30 Hz / 60 Hz / 120 Hz**), JIT code cache size (up to **1792 MB**), **Boost Virtual CPU Scheduling Priority** (CPU core thread reprioritization), **Faster Virtual Disk Writes**, **Faster Idle Wakeup**, **Superblocks Translation Optimization**, **Compact JIT Metadata**, and trimmed background logging overhead directly in **Settings**.
- **Standalone Mac App Mode (Experimental)**: Import `.dmg` or `.app` bundles from the Files app via the home screen **`+`** button to run supported macOS command-line tools and windowed applications directly via iDream's userland translation layer without booting a full desktop environment.
- **Clipboard & Shared Folder**: Run the auto-typed setup command (`curl -s http://10.0.2.4/.idream/install | sh`) in macOS Terminal and press Return to link **Files › iDream › Shared** to the `iDream` folder in your Mac home directory. Text copied in macOS syncs to the iPad clipboard automatically, and tapping the third button (Paste) in the top capsule toolbar types iPad clipboard text directly at the Mac cursor.
- **External Display Support**: Connecting a USB-C / HDMI monitor automatically switches to dual-screen mode—rendering macOS on the external display while keeping trackpad and keyboard controls on the iPad.

---

## Installation & Download

### Option 1 — Sideloading Source (AltStore / SideStore / LiveContainer)

Add the official iDream source URL to stay updated automatically:

```text
[https://raw.githubusercontent.com/JacobSalih/iDream/main/source.json](https://raw.githubusercontent.com/JacobSalih/iDream/main/source.json)
```

### Option 2 — Direct `.ipa` Download

Download the latest `.ipa` from the [**Releases page**](https://github.com/JacobSalih/iDream/releases) (or trigger a build in the **Actions** tab).

### Community & Support Chat

Join the official [**iDream Discord Server**](https://discord.gg/44CpTU2GE5) for test builds, setup help, logs troubleshooting, and development updates.

### System Requirements

- **OS Version**: iOS / iPadOS 17.0 or later (built-in StikJIT helper and computer-free on-device pairing require iOS / iPadOS 26 / 27+).
- **Chip**: Apple A14, M1, or newer.
- **JIT Access (Required)**: Supports **Built-in StikJIT** (iOS 26+ with LocalDevVPN / WireGuard), **StikDebug** (including inside **LiveContainer**), **TrollStore** (iOS 14.0–17.0), or **Jailbreak (Dopamine)**.
- **Storage**: ~**43 GB** free space recommended for local installation (using macOS Sequoia as reference: ~16 GB installer image auto-deletes after setup, leaving a ~24–26 GB disk image); use *"External Install → Save Locally"* or *"Full External SSD"* to drastically cut local storage requirements.

---

## Upgrading & ESign Signing Guide

To allow existing users migrating from upstream Henge / iPac builds to **upgrade seamlessly without losing installed macOS environments**, iDream preserves the compatible Bundle ID (`com.henge.app`), `UserDefaults` keys, and `machines.json` schema (all new fields are optional and backward-compatible).

### 1. Can I install directly over an existing version without losing my Mac data?

- **Yes, as long as both conditions below are met:**
  1. **Do NOT uninstall the old app first**: Deleting an iOS app wipes its sandbox (`Documents/Machines`, or legacy `Application Support/Machines` on older builds), including all local machines (machines stored on an external SSD are unaffected).
  2. **Sign with the same signing method / developer certificate (same Team ID + `com.henge.app`)**.
- If you previously signed with AltStore, SideStore, or your personal Apple ID, overwrite-install using the same Apple ID and tool—all machines, settings, and caches remain intact.

### 2. Can I sign with ESign? Are there any compatibility issues?

**Yes, you can sign and install with ESign**, provided you follow these four requirements:

1. **Certificate must include `get-task-allow` (Development Certificate)**:
   - Running emulated macOS on iOS / iPadOS requires attaching a debugger for **JIT**. Standard enterprise certificates or Ad-Hoc Distribution profiles lacking `get-task-allow` **cannot** attach StikDebug or built-in StikJIT.
   - **Fix**: Use a Development `.p12` + `.mobileprovision` pair and ensure ESign preserves/injects `get-task-allow`.
2. **Keep the App Extension (`PlugIns/HengeJITHelper.appex`)**:
   - When importing and signing in ESign, **do NOT enable "Remove all PlugIns / Extensions"**, or built-in computer-free StikJIT will fail and fall back to external StikDebug.
3. **Bundle ID & Overwriting Existing Data**:
   - Keep the default Bundle ID `com.henge.app`. However, if your existing install was signed by a different Team ID (e.g., personal free SideStore cert) and you switch to a different ESign cert, **iOS blocks cross-Team-ID overwrites**. In that case, move your Mac to an external SSD or export it out of `Documents/Exports/` first, then import it back after installing the newly signed build.
4. **Memory Entitlements (`increased-memory-limit` / `extended-virtual-addressing`)**:
   - If your provisioning profile does not authorize `com.apple.developer.kernel.increased-memory-limit` and `com.apple.developer.kernel.extended-virtual-addressing`, ESign will strip them during signing.
   - **Impact**: The app **still launches and runs**, automatically falling back to local APFS file-backed memory mapping (`ram.tmp`) when needed (slightly slower than builds holding full memory entitlements).

---

## Quick Usage Guides

### Enabling JIT Acceleration (Computer-Free, LiveContainer, or StikDebug)

- **iOS / iPadOS 26+ (Built-in StikJIT)**: Open the **Setup JIT** wizard, choose on-device pairing (iOS 27+) or import a `pairingFile.plist`, turn on **LocalDevVPN** (or **WireGuard**) from the App Store, and tap **Check Environment** → **Enable JIT**.
- **Using StikDebug / LiveContainer**: Launch JIT from the **Enable JIT** button inside iDream so it passes the custom debugger script automatically, rather than launching directly from StikDebug's app list. Inside **LiveContainer**, StikDebug JIT interception is supported out of the box.
- **TrollStore / Dopamine**: Supported natively on iOS 14–17.0 or jailbroken setups with no VPN required.

### Sharing Clipboard & Files Between iPad and Emulated macOS

1. Boot your emulated Mac, open **Terminal**, and ensure the macOS input source is set to **English (ABC)**.
2. Open iDream's top capsule toolbar **Info (i) › Clipboard & Folder Sharing › Auto-Type Setup Command**, switch back to macOS Terminal, press **Return**, and allow Local Network access if prompted.
3. Once configured:
   - iPad's **Files › iDream › Shared** maps directly to `~/iDream` inside macOS.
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

- After shutting down or restarting an emulated Mac, completely swipe-close iDream from the iOS App Switcher before booting another machine so iOS can reserve a fresh single-session JIT memory region.
- iPadOS intercepts certain system-wide keyboard shortcuts (such as `⌘ + Tab`).
- Due to dynamic binary translation overhead, performance is lower than native Apple Silicon hardware.

---

## Origins & Comparison

iDream builds upon [**Henge**](https://github.com/Leviidev/Henge), a great project for advancing macOS emulation on iOS and a solid foundation for building your own vision. It is the starting base that many setups grow from, so the right option depends on what you are looking for in macOS emulation:

| Aspect | Upstream Henge | iDream |
| :--- | :--- | :--- |
| **Scope & Philosophy** | A strong open-source foundation and reference base for exploring macOS emulation and building your own vision. | An actively maintained daily-driver build aimed at real work and gaming on iPad & iPhone: Apple ecosystem, Xcode self-hosting, portable SSDs, and native Metal 3D execution. |
| **Hardware Limits & Performance** | Conservative default resource caps suited for baseline setups. | Unlocked up to **16 GB RAM**, **8 CPU cores**, **1792 MB JIT code cache**, **CPU core thread reprioritization**, and **no-footprint kernel allocation**. |
| **Memory Unlock & JIT Workflow** | Includes built-in JIT; high-memory entitlements require external manual setup (**GetMoreRam**). | Includes built-in JIT, **automatic memory-entitlement provisioning** on launch (**GetMoreRam / iRAM+**), and **fixed StikDebug JIT interception inside LiveContainer**. |
| **Input, Stability & Maintenance** | Still carries some mouse/trackpad, keyboard, and IPSW handling quirks alongside less frequent updates. | Fixes **mouse/trackpad & Magic Keyboard input issues**, **floating keyboard responsiveness**, **IPSW download/validation loops**, and ships ongoing stability and diagnostic fixes. |
| **Apple Services & Store Ecosystem** | Standard emulated hardware identity for basic setups. | Full **Serial / MLB / Product Name / ECID / MAC** spoofing for working **iCloud (Family Sharing)**, **Mac App Store**, **iMessage/FaceTime**, and **Steam**. |
| **File Access & Portability** | Hidden sandbox storage and standard local VM management. | Visible `Documents/Machines` in the Files app with automatic migration, clear LiveContainer/JIT diagnostics, two-way image portability, and **external USB-C SSD plug-and-play**. |
| **I/O, Peripherals & Maintenance** | Standard virtual display and basic NAT networking. | **Camera (1080p/720p/480p) & mic passthrough**, **display resolution picker**, **mDNS/Bonjour local network bridge**, **external SSD auto-adaptation**, and **one-tap UI maintenance commands**. |
| **Standalone Mac Apps & Metal 3D** | Focused on the core VM workflow. | Actively expanding **standalone `.app` / `.dmg` execution** via userland ABI/syscall translation and **direct Metal GPU bridging** without booting the full desktop. |

Both projects have their place depending on what you want: Henge is a great starting point and base for developing the idea of macOS emulation on iOS, while iDream focuses on active updates, fixing day-to-day bugs, unlocked hardware, and a complete desktop-and-gaming workflow out of the box.

---

## Support & Donations

If **iDream** helps you run desktop macOS or Mac games on your iPad or iPhone and you want to support ongoing development, device testing, and standalone Metal translation research, crypto contributions are greatly appreciated:

| Asset | Network | Wallet Address |
| :--- | :--- | :--- |
| **USDT** | **TRC20** (Tron) | `TENJrs7EDAo1MDWQCVwW93p8jKgXgHqh7j` |
| **USDT** | **ERC20** (Ethereum) | `0x254e59E09234316851b7e63Bc00e523F8aC5cb88` |
| **USDC** | **ERC20** (Ethereum) | `0x2ca4862C257bE5E5b2314CF0F659E4cF861BA357` |

*(Please double-check the network before sending.)*

---

## License & Copyright

Released under the **GNU General Public License v3.0 or later ([GPL-3.0-or-later](LICENSE))**, derived from [`Leviidev/Henge`](https://github.com/Leviidev/Henge), [`BlkDev9/Henge`](https://github.com/BlkDev9/Henge), and [`iancheng64-cmd/ipac`](https://github.com/iancheng64-cmd/ipac). Because compiled binaries link `usbmuxd` and GPL components from `Husk`, distributed builds are also governed by the GPL; see [docs/licensing.md](docs/licensing.md) for details. Built-in high-memory entitlement provisioning references [`hugeBlack/GetMoreRam`](https://github.com/hugeBlack/GetMoreRam) and [`NexSideloading/iRAM-Plus`](https://github.com/NexSideloading/iRAM-Plus), utilizing the [`stossy11/StosSign`](https://github.com/stossy11/StosSign) SwiftPM package. Also references [`Thijs2004/CyPort`](https://github.com/Thijs2004/CyPort) (MIT License).

**Apple Copyright Notice**: Neither this repository nor any compiled `.ipa` releases contain any Apple macOS operating system images or boot firmware (`AVPBooter.vmapple2.bin`); all required system files are downloaded directly from Apple's official CDN by the user's device during installation.

**Attribution & UI Legal Notice (GPL-3.0 Sections 5(d) & 7):** Any redistribution, fork, or derivative work incorporating code from this repository must preserve clear attribution to **iDream** by **Jacob Salih** (https://github.com/JacobSalih/iDream) both in source/documentation and within the application's interactive user interface (Settings/About) alongside upstream Henge credits.
