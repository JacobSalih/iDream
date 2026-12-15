# iDream Dev State

- Base: `main` (`c7b8446`) — ARM64 JIT with ring cache (`host/jit_region.c`), AMX (`core/amx.c`), walk cache (`core/mmu.c`), persistent `trans_cache` (`core/trans_cache.c`), iCloud/account compatibility (`host/legacy_vmm.c`, `host/dt_fixup.c`), macOS 27.2/27.3 + IPSW validation (`Installer.swift`).
- Native Touch: 5-finger USB HID digitizer on xHCI port 5 (`devices/xhci.{h,c}`), epoch bridge (`host/native_touch.{h,c}`, `host/vm.c`, `host/share.c`), guest companion `Henge Touch Agent.app` supervised via stdio by `tools/henge-agent.m`, iOS UI `NativeTouchSession.swift` + `NativeTouchSurface.swift` in `SessionView.swift` & `SettingsView.swift`, built via `Makefile` & `ios/project.yml`.
- Next: Run `Build iDream IPA` workflow (`xcode-27`) to verify `xcodebuild` output across `b42617b` + native touch.
