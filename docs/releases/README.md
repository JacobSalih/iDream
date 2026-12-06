# iDream Releases

Default local output directory for packaged builds is `~/Downloads/iDream-Releases/`, with each version placed in its own folder alongside `README.md`.

| Version | Notes | Status |
| --- | --- | --- |
| 0.6.2 / Build 121 (Fork Base) | Rebranded to iDream while preserving `com.henge.app` bundle ID for seamless in-place upgrades; fixed Apple Developer Services authentication headers (`X-Mme-Client-Info` and `User-Agent`) and added live header overrides in Advanced Anisette v3 settings | Active Development |
| 0.6.1 / Build 120 (Upstream iDream) | 1 GB JIT + compact metadata, 6-core scheduling, host disk cache, sparse IJC invalidation, smart kicker, loop exit hoisting (`HV_HOIST_CHECK=1`), and range TLBI optimizations | Upstream Base |

## Packaging

```sh
zsh ios/scripts/package_ipa.sh
```

The packaging script names the output artifact using the app's `CFBundleShortVersionString` and `CFBundleVersion`, and copies `docs/releases/v<version>-build<build>.md` into the release folder if present (otherwise generating a default summary).

- Use `HENGE_RELEASE_ROOT` to override the output directory or `HENGE_IPA_OUT` to specify a single output path.
- Pass `--trollstore` to output a `.tipa` package without overwriting the standard `.ipa`.

## Installation & Data

- Keep the Bundle ID (`com.henge.app`) and signing Team ID identical to install updates directly over existing builds.
- Do not uninstall the existing app before upgrading, or local VMs and settings will be wiped.
- Packaged `.ipa` files are ad-hoc signed and require SideStore, AltStore, or LiveContainer plus JIT activation.
- Apple macOS restore images and Boot ROM are not bundled and are fetched on-device.
