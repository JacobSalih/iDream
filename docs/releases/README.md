# iDream Releases

Default local output directory for packaged builds is `~/Downloads/iDream-Releases/`, with each version placed in its own folder alongside `README.md`.

| Version | Notes | Status |
| --- | --- | --- |
| [0.0.4](v0.0.4.md) | Native ARM64 apps & games on Metal (Cyberpunk 2077 up to 65 avg FPS / Path Tracing ~20 avg FPS on iPad Pro M5), adaptive CPU cores & RAM, gamepad passthrough, built-in archive extractor, macOS 27.3, improved Apple ID / iCloud Drive, JIT pool 1536→1792 MB, rebuilt `~/iDream` WebDAV share & `v2` agent, Xcode self-hosting, Liquid Glass icon, macOS 27.2 IPSW fix, and visible `Documents/Machines` storage | Active Release |
| [0.0.3](v0.0.3.md) | UVC 1.1 Front Camera passthrough (480p/720p/1080p) with multi-TRB MJPEG fixes, live Microphone input (`virtio-snd`), Bonjour / mDNS local network bridge (`224.0.0.251:5353`), expanded Display presets, redesigned Session Details UI with one-tap Terminal commands, and LiveContainer JIT / stability polish | Previous Release |
| [0.0.2](v0.0.2.md) | Full native Apple Account (iCloud) & Family Sharing on macOS 27.2 (Golden Gate), live `IODeviceTree` root `compatible` spoofing (`dt_fixup`) bypassing `MobileGestalt` VM checks, GSA / Anisette provisioning fix (`VMM=0`), MacBook Pro 14-inch (`Mac17,13`, M5 Pro) preset & unified ECID identity | Previous Release |
| [0.0.1](v0.0.1.md) | Initial public iDream release: full rebrand preserving `com.henge.app`, Apple Silicon M5 hardware identity spoofing, 512 GB virtual SSD expansion, fixed Apple Developer auth & live Anisette overrides, built-in StikJIT & GetMoreRam (`No-Footprint` RAM), 120 Hz Metal GPU tuning, portable USB-C SSD support, Sill trackpad/direct touch & standalone Mac app mode | Previous Release |

## Packaging

```sh
zsh ios/scripts/package_ipa.sh
```

The packaging script names the output artifact using the app's `CFBundleShortVersionString` and `CFBundleVersion`, and copies `docs/releases/v<version>.md` into the release folder if present (otherwise generating a default summary).

- Use `HENGE_RELEASE_ROOT` to override the output directory or `HENGE_IPA_OUT` to specify a single output path (e.g., `HENGE_IPA_OUT=./iDream-v0.0.4.ipa`).

## Installation & Data

- Keep the Bundle ID (`com.henge.app`) and signing Team ID identical to install updates directly over existing builds.
- Do not uninstall the existing app before upgrading, or local VMs and settings will be wiped.
- Packaged `.ipa` files are ad-hoc signed and require SideStore, AltStore, or LiveContainer plus JIT activation.
- Apple macOS restore images and Boot ROM are not bundled and are fetched on-device.
