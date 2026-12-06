# iDream Releases

Default local output directory for packaged builds is `~/Downloads/iDream-Releases/`, with each version placed in its own folder alongside `README.md`.

| Version | Notes | Status |
| --- | --- | --- |
| [0.0.1 / Build 1](v0.0.1-build1.md) | Initial iDream release: full rebrand preserving `com.henge.app` bundle ID, fixed Apple Developer Services authentication headers with live overrides, arm64-to-arm64 JIT engine, Metal GPU acceleration, built-in StikJIT & GetMoreRam, and standalone IPSW macOS installer | Active Release |

## Packaging

```sh
zsh ios/scripts/package_ipa.sh
```

The packaging script names the output artifact using the app's `CFBundleShortVersionString` and `CFBundleVersion`, and copies `docs/releases/v<version>-build<build>.md` into the release folder if present (otherwise generating a default summary).

- Use `HENGE_RELEASE_ROOT` to override the output directory or `HENGE_IPA_OUT` to specify a single output path.

## Installation & Data

- Keep the Bundle ID (`com.henge.app`) and signing Team ID identical to install updates directly over existing builds.
- Do not uninstall the existing app before upgrading, or local VMs and settings will be wiped.
- Packaged `.ipa` files are ad-hoc signed and require SideStore, AltStore, or LiveContainer plus JIT activation.
- Apple macOS restore images and Boot ROM are not bundled and are fetched on-device.
