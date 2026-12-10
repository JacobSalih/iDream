# iDream Architectural Blueprint

This document maps the current `/workspaces/iDream` tree. The repository started
from Henge 0.3 (`619e34a`, "initial commit") and has since accumulated iDream
features. It intentionally excludes vendored third-party implementations from
the subsystem-level detail, except where they are linked into the app.

## 1. System Overview

```text
Swift/UIKit application (ios/Henge)
  |  C bridge declarations: HengeBridge.h, Native/henge-vm.h, henge-ios-jit.h
  v
Native iOS glue (ios/Henge/Native)
  |  HvVmConfig / HvMachine / HvVmapple
  v
Host lifecycle and platform services (host/)
  |  CPUs, RAM, disk, input, snapshot, device-tree fixup, networking
  v
Core engine (core/)
  |  JIT translation, dispatch, MMU/TLB, instruction emulation
  v
Virtual devices (devices/)
  |  GIC, PCIe, virtio, xHCI, PVG, config/RTC/platform MMIO
  v
Guest macOS ARM64
```

The Mac-host executable uses the same core and devices but replaces the iOS
JIT bridge with `host/main.c`, `host/hvf_ref.c`, and native macOS graphics
backends. The iOS app is an arm64 application with a static engine library,
`libhengevm.a`, and a separate translation-layer library, `libhengetl.a`.

## 2. Entry Points and Build Graph

### `ios/project.yml`

- **Purpose:** Generates the iOS Xcode project; defines app/helper targets,
  entitlements, linked frameworks, static libraries, and build phases.
- **Key settings/symbols:** `HENGE_BUNDLE_IDENTIFIER`, `HENGE_ENTITLEMENTS`,
  `SWIFT_OBJC_BRIDGING_HEADER`, `HEADER_SEARCH_PATHS`,
  `OTHER_LDFLAGS`, `Henge`, `HengeJITHelper`.
- **Dependencies:** `libhengevm.a`, `libhengerestore.a`, `libhengetl.a`,
  `libslirp`, `StosSign`, `StikJIT.xcframework`, Metal/IOSurface/AudioToolbox.
- **Cross-subsystem path:** The app source imports C APIs through
  `Henge/HengeBridge.h`; pre-build scripts run `make ios-lib`,
  `build_ios_restore.sh`, and the helper/sample-image builders.
- **iDream additions:** iOS 17 app target; iOS 26 JIT helper; embedded
  StikJIT; Henge/MoreRam; external storage and phone-SSD tooling; localized
  resources and custom app icon.

### `Makefile`

- **Purpose:** Builds the native Mac executable, tests, iOS static libraries,
  restore stack, translation layer, and bundled helper/sample DMG.
- **Key variables:** `CORE`, `HOST`, `DEV`, `ENGINE`, `IOS_SRC`, `IOS_OBJ`,
  `TL_SRC`, `TL_IOS_OBJ`, `RESTORE_OBJ`.
- **Key targets:** `all`, `test`, `test-core`, `hengevm`, `hengevm-ref`,
  `ios-lib`, `test_vm_lifecycle`, `test_pvg_lifecycle`, `test_dt_fixup`,
  `test_tl_glue`, `test-tl-glue`.
- **Cross-subsystem path:** `core/*.c` and `host/*.c` are compiled into the
  engine; `devices/*.c` and `pvg_metal.m` provide device implementations;
  iOS uses `IOS_SRC` plus `host/prof_ios.c` and `host/enter.S`.
- **iDream additions:** iOS engine build; restore library; translation layer;
  compact JIT metadata tests; phone storage and external-storage tests;
  `test_input_delivery`, `test_vm_lifecycle`, `test_sill_controls`.

### Entitlements and packaging

- [`ios/Henge/Henge.entitlements`](/workspaces/iDream/ios/Henge/Henge.entitlements):
  requests `get-task-allow`, `dynamic-codesigning`,
  `com.apple.developer.kernel.increased-memory-limit`, and
  `com.apple.developer.kernel.extended-virtual-addressing`.
- [`ios/Henge/Henge.personal.entitlements`](/workspaces/iDream/ios/Henge/Henge.personal.entitlements):
  personal-team subset: debugger attach and increased memory only.
- [`host/hvf_ref.entitlements`](/workspaces/iDream/host/hvf_ref.entitlements):
  Hypervisor.framework entitlement for the macOS reference runner.
- [`ios/Henge/Info.plist`](/workspaces/iDream/ios/Henge/Info.plist):
  app capability and scene declarations.
- [`ios/scripts/package_ipa.sh`](/workspaces/iDream/ios/scripts/package_ipa.sh):
  package/signing workflow.
- **Custom feature:** Entitlement presence is checked at runtime, not assumed
  from the requested plist.

## 3. `ios/Henge`: Swift Application and UI

### Application lifecycle and navigation

- [`HengeApp.swift`](/workspaces/iDream/ios/Henge/HengeApp.swift):
  `HengeApp`, `RootView`, `Tab`; app scene, global state, tab navigation.
- [`HengeAppDelegate.swift`](/workspaces/iDream/ios/Henge/HengeAppDelegate.swift):
  UIKit application delegate and lifecycle hooks.
- [`HomeView.swift`](/workspaces/iDream/ios/Henge/HomeView.swift):
  machine cards, create/import/start controls, external storage status.
- [`Machines.swift`](/workspaces/iDream/ios/Henge/Machines.swift):
  `Machines`, `MachineSummary`, persistence/import/export, machine lifecycle.
- [`VirtualMac.swift`](/workspaces/iDream/ios/Henge/VirtualMac.swift):
  `VirtualMac`, `MacHardwareIdentity`; persistent RAM, CPUs, disk, screen,
  identity, and external-drive fields.
- [`SessionView.swift`](/workspaces/iDream/ios/Henge/SessionView.swift):
  session orchestration, boot/resume, display, input, HUD, snapshots,
  hardware identity injection.
- [`StoppedMacView.swift`](/workspaces/iDream/ios/Henge/StoppedMacView.swift):
  stopped/error/restart presentation.
- [`SessionPowerAction.swift`](/workspaces/iDream/ios/Henge/SessionPowerAction.swift):
  `SessionPowerAction` maps native state and UI state to actions.
- [`InstantResume.swift`](/workspaces/iDream/ios/Henge/InstantResume.swift):
  `InstantResume`, background save/resume policy.
- [`Autopilot.swift`](/workspaces/iDream/ios/Henge/Autopilot.swift):
  document-driven automation commands for test/demo workflows.

**Cross-subsystem dependencies:** These types call `henge_vm_*`,
`henge_ios_*`, and `henge_tl_*` from the bridging header. `Machines` owns
the persisted `VirtualMac`; `SessionView` converts it to `HvVmConfig` through
the C bridge.

### Machine configuration and custom iDream features

- [`MacSettingsView.swift`](/workspaces/iDream/ios/Henge/MacSettingsView.swift):
  memory/CPU/disk/identity controls; `MacSettingsView`, `identityField`,
  `resizeCommandBox`.
- [`GuestRAMBudget.swift`](/workspaces/iDream/ios/Henge/GuestRAMBudget.swift):
  `GuestRAMBudget`, `Notice`; validates 1–16 GiB and computes host pressure.
- [`GuestMemory.swift`](/workspaces/iDream/ios/Henge/GuestMemory.swift):
  `GuestMemory.prepare`; creates `ram.tmp`, sets `HV_RAM_FILE`, checks free
  storage and contiguous mapping room.
- [`MemoryStatusView.swift`](/workspaces/iDream/ios/Henge/MemoryStatusView.swift):
  live memory-budget presentation.
- [`Hardware.swift`](/workspaces/iDream/ios/Henge/Hardware.swift):
  `Device`, `HardwareKeys`, `PointerLock`, `HardwareMouse`; 8-engine-CPU
  cap, host RAM adaptation, physical mouse, Magic Keyboard, pointer lock.
- [`DeviceIdentity.swift`](/workspaces/iDream/ios/Henge/DeviceIdentity.swift):
  `DeviceIdentity`, `Device`; host model/chip table and macOS icon snapping.
- [`Entitlements.swift`](/workspaces/iDream/ios/Henge/Entitlements.swift):
  `Entitlements.has`, `increasedMemory`, `extendedAddressing`,
  `memoryLimitAtLaunch`; runtime SecTask entitlement inspection.
- [`EngineTuning.swift`](/workspaces/iDream/ios/Henge/EngineTuning.swift):
  `EngineTuning`; environment knobs for refresh, WFI, flush, QoS,
  superblocks, compact metadata, trace.
- [`SettingsView.swift`](/workspaces/iDream/ios/Henge/SettingsView.swift):
  app-wide JIT, memory, input, performance, storage, appearance controls.
- [`MoreRam/MoreRamManager.swift`](/workspaces/iDream/ios/Henge/MoreRam/MoreRamManager.swift):
  `MoreRamKeychain`, `MoreRamAnisette`, `MoreRamManager`; Apple-ID/Anisette
  flow for increased-memory entitlement provisioning.
- [`MoreRam/MoreRamOperationState.swift`](/workspaces/iDream/ios/Henge/MoreRam/MoreRamOperationState.swift):
  operation state machine.
- [`MoreRam/MoreRamView.swift`](/workspaces/iDream/ios/Henge/MoreRam/MoreRamView.swift):
  credential and entitlement UI.

**Custom iDream features preserved here:**

- Up to **8 guest CPUs** (`HV_MAX_CPUS`, `Device.maxEngineCPUs`,
  `VirtualMac.configuredCPUs/effectiveCPUs`).
- 1–16 GiB portable RAM, all-physical-RAM allocation, adaptive RAM/CPU,
  and high-risk notices.
- `henge_ios_release_high_hold()` before boot and `ram.tmp` file-backed RAM.
- Runtime entitlement checks and GetMoreRam/Apple-ID provisioning.
- Persisted and editable serial, MLB, board ID, model, chip, and en0 MAC.
- Host identity reporting and OS-aware model-ID snapping.
- Disk expansion (`diskutil apfs resizeContainer`) and portable SSD safety.
- 30/60/120 Hz display controls and JIT cache-size controls.
- External storage, machine manifests, and per-machine auto-adaptation.

### Input and trackpad

- [`Input.swift`](/workspaces/iDream/ios/Henge/Input.swift):
  `KeyboardCatcher`, `KeyListener`, `CatcherView`, `Keys`, `StickyKeys`,
  `ModifierRow`; hardware/on-screen keyboard bridge.
- [`Trackpad.swift`](/workspaces/iDream/ios/Henge/Trackpad.swift):
  `Trackpad`, `Trackpad.Surface`; UIKit touch capture and native bridge.
- [`SillTouchEngine.swift`](/workspaces/iDream/ios/Henge/SillTouchEngine.swift):
  `SillTouchEngine`, `SillTouchSample`, `SillTouchAction`,
  `TrackpadTouchMode`; pure testable gesture engine.
- [`SillKeyboardModel.swift`](/workspaces/iDream/ios/Henge/SillKeyboardModel.swift):
  visual keyboard model.
- [`SillVirtualKeyboardView.swift`](/workspaces/iDream/ios/Henge/SillVirtualKeyboardView.swift):
  visual keyboard UI.
- [`PhysicalMouseButtons.swift`](/workspaces/iDream/ios/Henge/PhysicalMouseButtons.swift):
  physical button remapping and duplicate-click handling.
- [`VolumeClicks.swift`](/workspaces/iDream/ios/Henge/VolumeClicks.swift):
  touchscreen/volume-button click modes.

**Custom iDream features:** Sill multi-touch Magic Trackpad 2 mode, direct
touch-pointer mode, four-finger HUD toggle, native Magic Keyboard HID input,
physical mouse scroll and button remapping, sticky modifiers, and
tap/hold/drag pulse handling.

### Display and presentation

- [`MacScreen.swift`](/workspaces/iDream/ios/Henge/MacScreen.swift):
  main MAC display view and Metal layer attachment.
- [`BootDisplay.swift`](/workspaces/iDream/ios/Henge/BootDisplay.swift):
  boot framebuffer presentation.
- [`BootFrameCapture.swift`](/workspaces/iDream/ios/Henge/BootFrameCapture.swift):
  frame capture helper.
- [`DisplayRouter.swift`](/workspaces/iDream/ios/Henge/DisplayRouter.swift):
  `DisplayRouter`, `DisplayTargetSelection`; internal/external routing.
- [`ExternalMacDisplay.swift`](/workspaces/iDream/ios/Henge/ExternalMacDisplay.swift):
  external display presentation.
- [`ExternalDisplaySceneDelegate.swift`](/workspaces/iDream/ios/Henge/ExternalDisplaySceneDelegate.swift):
  `ExternalDisplaySceneDelegate`.
- [`LegacyExternalDisplay.swift`](/workspaces/iDream/ios/Henge/LegacyExternalDisplay.swift):
  compatibility display path.
- [`ExternalScreenPlan.swift`](/workspaces/iDream/ios/Henge/ExternalScreenPlan.swift):
  external display geometry.
- [`MacPresentation.swift`](/workspaces/iDream/ios/Henge/MacPresentation.swift):
  presentation state.

### Installation, storage, and restore

- [`Installer.swift`](/workspaces/iDream/ios/Henge/Installer.swift):
  `MacOSRelease`, `Installer`; IPSW download and restore orchestration.
- [`InstallView.swift`](/workspaces/iDream/ios/Henge/InstallView.swift):
  restore UI.
- [`BootROM.swift`](/workspaces/iDream/ios/Henge/BootROM.swift):
  ROM discovery/validation.
- [`RestoreImageValidation.swift`](/workspaces/iDream/ios/Henge/RestoreImageValidation.swift):
  archive fingerprint and validation cache.
- [`RangedDownload.swift`](/workspaces/iDream/ios/Henge/RangedDownload.swift):
  ranged/resumable download.
- [`ExternalInstallStorage.swift`](/workspaces/iDream/ios/Henge/ExternalInstallStorage.swift):
  external SSD selection and free-space handling.
- [`MachineStorageSafety.swift`](/workspaces/iDream/ios/Henge/MachineStorageSafety.swift):
  machine storage safety checks.
- [`PortableMachineManifest.swift`](/workspaces/iDream/ios/Henge/PortableMachineManifest.swift):
  portable machine manifest.
- [`ExternalDrive...` files](/workspaces/iDream/ios/Henge):
  external drive target/plan support.

### Sharing, apps, logging, and localization

- [`Sharing.swift`](/workspaces/iDream/ios/Henge/Sharing.swift):
  guest clipboard/shared folder bridge.
- [`MacApps.swift`](/workspaces/iDream/ios/Henge/MacApps.swift):
  standalone Mac app import/run UI.
- [`HengeLog.swift`](/workspaces/iDream/ios/Henge/HengeLog.swift):
  centralized log file.
- [`NativeLogTail.swift`](/workspaces/iDream/ios/Henge/NativeLogTail.swift):
  native log tail.
- [`AppLanguage.swift`](/workspaces/iDream/ios/Henge/AppLanguage.swift),
  [`AppLanguageScope.swift`](/workspaces/iDream/ios/Henge/AppLanguageScope.swift):
  localization scope.
- [`Resources/Localizable.xcstrings`](/workspaces/iDream/ios/Henge/Resources/Localizable.xcstrings):
  localized strings.
- [`Theme.swift`](/workspaces/iDream/ios/Henge/Theme.swift):
  UI theme.

## 4. Swift-to-C/Obj-C Bridge

### `ios/Henge/HengeBridge.h`

- **Purpose:** Umbrella header imported into Swift.
- **Key includes:** `henge-ios-jit.h`, `henge-vm.h`, `henge-tl.h`,
  `HuskRPPairing.h`, `hvsparse.h`, `ipsw_validate.h`.
- **Data path:** Swift calls C functions, while Obj-C/Swift callbacks and
  `CAMetalLayer` pointers cross through `void *`.

### `ios/Henge/Native/henge-vm.h`

Key APIs:

- `henge_vm_boot`, `henge_vm_install`, `henge_vm_resume`
- `henge_vm_pause`, `henge_vm_save`, `henge_vm_continue`
- `henge_vm_state`, `henge_vm_generation`, `henge_vm_exit_outcome`
- `henge_vm_set_hardware_identity`, `henge_vm_set_recovery`
- `henge_vm_key`, `henge_vm_key_hid`, `henge_vm_mouse_*`,
  `henge_vm_touch*`, `henge_vm_absolute_pointer`
- `henge_vm_set_display_layer`, `henge_vm_gpu_frames`,
  `henge_vm_boot_display`
- `henge_largest_mapping_mb`, `henge_available_memory`,
  `henge_vm_can_no_footprint`

### `ios/Henge/Native/henge-vm.c`

- **Purpose:** Owns the iOS-facing VM state machine and translates Swift
  requests into `HvVmConfig`/`host/vm.c`.
- **Key globals:** `state`, `generation`, `identity_*`, `recovery_boot`,
  `installer_session`.
- **Key functions:** `henge_vm_set_hardware_identity`,
  `henge_vm_boot`, `henge_vm_install`, `henge_vm_pause`,
  `henge_vm_save`, `henge_vm_resume`, `henge_vm_stop`,
  `henge_vm_set_display_layer`, `henge_vm_touch`.
- **Dependencies:** `host/vm.c`, `host/snapshot.c`, `host/install.c`,
  `host/net_slirp.c`, `host/share.c`, `host/dns_proxy.c`,
  `henge-ios-jit.c`, `pvg_lite.c`.
- **Custom additions:** identity fields, recovery boot, 8-CPU config,
  high-room release, instant resume, output outcome classification.

### `ios/Henge/Native/henge-ios-jit.h/.c`

- **Purpose:** Acquires and verifies executable memory on iOS; supports
  StikDebug/BreakpointJIT, debugger-attached dual mappings, and fallback
  MAP_JIT.
- **Key symbols:** `HengeDualMapping`, `henge_ios_jit_prewarm`,
  `henge_ios_jit_allocate`, `henge_ios_jit_get_mapping`,
  `henge_ios_jit_mapjit_works`, `henge_ios_take_high_room`,
  `henge_ios_release_high_hold`, `henge_ios_available_memory`.
- **Custom additions:** one-shot prewarm, SIGTRAP/SIGBUS guard,
  high-address reservation hold/release, dual-mapping self-test,
  jetsam footprint logging.

### JIT helper

- [`HengeJITHelper/HengeJITHelper.swift`](/workspaces/iDream/ios/HengeJITHelper/HengeJITHelper.swift):
  iOS 26 debugger helper process.
- [`HengeJITMessages.swift`](/workspaces/iDream/ios/HengeJITHelper/HengeJITMessages.swift):
  IPC messages.
- [`RSDPortResolver.swift`](/workspaces/iDream/ios/HengeJITHelper/RSDPortResolver.swift),
  [`RSDPortScanner.swift`](/workspaces/iDream/ios/HengeJITHelper/RSDPortScanner.swift):
  debugger connection discovery.

## 5. `host`: VM Lifecycle and Host Services

### Core host files

- [`host/vm.h`](/workspaces/iDream/host/vm.h):
  `HvVmConfig`, `HvBootDisplay`; public host VM API.
- [`host/vm.c`](/workspaces/iDream/host/vm.c):
  `m`, `cpus`, `board`; VM create/destroy, CPU threads, stop/pause/resume,
  display polling, signal diagnostics, input forwarding.
- [`host/main.c`](/workspaces/iDream/host/main.c):
  macOS command-line runner, profiles, input, snapshot CLI, option parsing.
- [`host/hvf_ref.c`](/workspaces/iDream/host/hvf_ref.c):
  Hypervisor.framework reference backend.
- [`host/enter.S`](/workspaces/iDream/host/enter.S):
  guest/host assembly transition and register save/restore.
- [`host/jit_region.c/.h`](/workspaces/iDream/host/jit_region.c):
  `HvJitRegion`; MAP_JIT/split-W^X allocation, write/finish primitives.
- [`host/disk.c/.h`](/workspaces/iDream/host/disk.c):
  disk file I/O, async/scattered I/O and flush.
- [`host/snapshot.c/.h`](/workspaces/iDream/host/snapshot.c):
  `SnapHeader`, `CpuState`, `hv_snapshot_save`, `hv_snapshot_restore`,
  identity/fingerprint checks.

**Dependencies:** `host/vm.c` constructs `HvMachine`, `HvVmapple`, CPUs,
disks, JIT region, and device tree fixup. `core/machine.c` owns JIT metadata
and CPU caches; `devices/vmapple.c` owns the virtual board.

### Device tree and hardware identity

- [`host/dt_fixup.h`](/workspaces/iDream/host/dt_fixup.h):
  `hv_dt_fixup_start`, `hv_dt_fixup_run`, `hv_dt_fixup_poll`,
  `hv_dt_fixup_tree`, `hv_dt_fixup_blob`, `hv_dt_fixup_stop`.
- [`host/dt_fixup.c`](/workspaces/iDream/host/dt_fixup.c):
  FDT/ADT scanning, boot_args discovery, in-place model/name/MLB patching,
  background scan thread.
- [`devices/cfg.c/.h`](/workspaces/iDream/devices/cfg.c):
  `VMAppleCfg`, `HvCfgParams`, `hv_cfg_create`; config-region layout.
- [`devices/vmapple.c/.h`](/workspaces/iDream/devices/vmapple.c):
  virtual Mac board, RAM backing, ROM, device attachment.

**Custom iDream identity additions:** `HvVmConfig.serial/model/soc_name/
product_name/model_id/mlb/mac_en0`; Swift persisted identity fields;
`patch_mlb_near`, `patch_model_in_place`, and explicit MLB config offset
`0x560`. The current MLB generator is a 17-character shape without a
checksum, unlike the blkdev9 implementation.

### Networking, sharing, audio, USB

- [`host/net_slirp.c/.h`](/workspaces/iDream/host/net_slirp.c):
  libslirp host networking.
- [`host/dns_proxy.c/.h`](/workspaces/iDream/host/dns_proxy.c):
  guest DNS forwarding.
- [`host/share.c/.h`](/workspaces/iDream/host/share.c):
  shared folder and clipboard agent.
- [`host/audio_mac.c/.h`](/workspaces/iDream/host/audio_mac.c):
  macOS audio backend.
- [`host/usb_host.c/.h`](/workspaces/iDream/host/usb_host.c):
  host USB plumbing.
- [`host/install.c/.h`](/workspaces/iDream/host/install.c):
  restore/install worker.
- [`host/ipsw_validate.c/.h`](/workspaces/iDream/host/ipsw_validate.c):
  IPSW archive validation.
- [`host/hvsparse.c/.h`](/workspaces/iDream/host/hvsparse.c):
  sparse file parser.
- [`host/curl_shim.m`](/workspaces/iDream/host/curl_shim.m):
  URLSession-backed libcurl shim.

## 6. `core`: CPU, JIT, MMU, and Translation

### Machine and CPU state

- [`core/machine.h`](/workspaces/iDream/core/machine.h):
  `HvJitMetadata`, `HvRam`, `HvMmio`, `HvBlock`, `HvStats`,
  `HvTlbStash`, `HvPerCpu`, `HvMachine`; `HV_MAX_CPUS=8`,
  `HV_BLOCK_HASH`, `HV_JC_BITS`, `HV_MAX_BLOCKS`, `HV_MAX_SLOTS`.
- [`core/machine.c`](/workspaces/iDream/core/machine.c):
  `hv_machine_init`, `hv_machine_init_jit`, `hv_machine_add_ram`,
  `hv_machine_add_mmio`, `hv_invalidate_code`, `hv_dma_written`,
  `hv_machine_free`, `hv_cpu_wake`, `hv_machine_halt`.
- [`core/cpu.h`](/workspaces/iDream/core/cpu.h):
  `HvTlbEntry`, `HvCpu`, `HvHaltReason`; fixed offsets and
  `HV_TLB_BITS=14`, `HV_IJC_BITS=18`, `HV_USER_FILLS=2048`,
  `HV_KERNEL_FILLS=4096`.
- [`core/dispatch.h/.c`](/workspaces/iDream/core/dispatch.c):
  `hv_run`, `hv_run_one`, `hv_flush_blocks`, `hv_enter`,
  `hv_helper`, `fast_resume`, `lookup`, `block_flags`.
- [`core/exception.h/.c`](/workspaces/iDream/core/exception.c):
  exception classes and `hv_take_exception`, `hv_raise_*`,
  `hv_exception_insn`.

### Translator and instruction decode

- [`core/translate.h`](/workspaces/iDream/core/translate.h):
  `HvHelperInfo`, `HV_MAX_BLOCK_INSNS`, `hv_translate_block`,
  `hv_translate_emit`, `hv_translate_place`.
- [`core/translate.c`](/workspaces/iDream/core/translate.c):
  emit/placement engine, hot/cold split, literal pool, branch relocs,
  chainable exits, TLB fast path, superblocks.
- [`core/classify.h/.c`](/workspaces/iDream/core/classify.c):
  `HvInsnKind`, `hv_classify`, `hv_insn_kind_name`.
- [`core/operands.h/.c`](/workspaces/iDream/core/operands.c):
  instruction operand decoding.
- [`core/memop.h/.c`](/workspaces/iDream/core/memop.c):
  `HvMemOp`, `hv_mem_decode`, `hv_mem_emulate`, `hv_vmem_xfer`.
- [`core/sysreg.h/.c`](/workspaces/iDream/core/sysreg.c):
  `hv_sysreg_mrs`, `hv_sysreg_msr`, `hv_sysreg_sys`,
  `hv_tlbi_apply`, `hv_ic_ivau_drops`.

### MMU/TLB

- [`core/mmu.h`](/workspaces/iDream/core/mmu.h):
  `HvWalk`, `HvAccess`, `hv_mmu_walk`, `hv_tlb_refill`,
  `hv_tlb_flush_*`, `hv_ijc_*`, `hv_mmu_access`, `hv_mmu_fetch`.
- [`core/mmu.c`](/workspaces/iDream/core/mmu.c):
  page-table walk, TLB fill/drop, indirect-branch cache, per-page write
  hints, TLB stash, remote TLBI coordination.

**Current architecture:** 14-bit TLB indices, 16-bit fill-list slots,
3 TLB tables plus a kernel table, 2-way indirect branch cache, direct-mapped
front cache, and 8 CPU instances. The JIT uses an atomic reserve-and-place
model and full flushes when the region/table is exhausted.

## 7. `devices`: Virtual Board and Peripheral Models

### Board and core peripherals

- [`devices/vmapple.h/.c`](/workspaces/iDream/devices/vmapple.c):
  `HvVmapple`, `VMAPPLE_*`, `hv_vmapple_create`, `hv_vmapple_load_rom`,
  `hv_vmapple_reset_cpu`, `hv_vmapple_destroy`.
- [`devices/cfg.h/.c`](/workspaces/iDream/devices/cfg.c):
  `HvCfgParams`, `VMAppleCfg`, `hv_cfg_create`.
- [`devices/gicv3.h/.c`](/workspaces/iDream/devices/gicv3.c):
  `HvGic`, `HvGicCpu`, `hv_gicv3_create`, `hv_gicv3_set_irq`,
  `hv_gicv3_pend`, `hv_gicv3_update`.
- [`devices/timer.h/.c`](/workspaces/iDream/devices/timer.c):
  guest timer update.
- [`devices/pl011.h/.c`](/workspaces/iDream/devices/pl011.c):
  UART.
- [`devices/pl031.h/.c`](/workspaces/iDream/devices/pl031.c):
  RTC.
- [`devices/pl061.h/.c`](/workspaces/iDream/devices/pl061.c):
  GPIO.
- [`devices/aes.h/.c`](/workspaces/iDream/devices/aes.c):
  AES MMIO.
- [`devices/bdif.h/.c`](/workspaces/iDream/devices/bdif.c):
  boot-device interface.
- [`devices/pcie.h/.c`](/workspaces/iDream/devices/pcie.c):
  PCIe ECAM/MMIO and MSI.

### Virtio

- [`devices/virtio.h/.c`](/workspaces/iDream/devices/virtio.c):
  `HvVirtio`, virtqueue primitives, config and interrupt handling.
- [`devices/virtio_blk.h/.c`](/workspaces/iDream/devices/virtio_blk.c):
  `HvVirtioBlk`, worker threads, flush/barrier ordering.
- [`devices/virtio_net.h/.c`](/workspaces/iDream/devices/virtio_net.c):
  `HvVirtioNet`, TX/RX.
- [`devices/virtio_input.h/.c`](/workspaces/iDream/devices/virtio_input.c):
  keyboard/mouse input.
- [`devices/virtio_snd.h/.c`](/workspaces/iDream/devices/virtio_snd.c):
  audio.
- [`devices/virtio_balloon.h/.c`](/workspaces/iDream/devices/virtio_balloon.c):
  balloon.
- [`devices/virtio_usb.h/.c`](/workspaces/iDream/devices/virtio_usb.c):
  installer USB device transport.

### xHCI and USB

- [`devices/xhci.h/.c`](/workspaces/iDream/devices/xhci.c):
  `HvXhci`, `HvXhciRing`, `hv_xhci_create`, `hv_xhci_poll`,
  `hv_xhci_touch`, `hv_xhci_touch_frame`, `hv_xhci_touch_button`.
- **Current devices:** keyboard, Magic Trackpad 2, absolute pointer.
- **Custom iDream additions:** HID report descriptors, sensor register
  emulation, native touch coordinate scaling, 2-finger and 3-finger UI
  integration through Swift.

### Graphics

- [`devices/pvg.h`](/workspaces/iDream/devices/pvg.h):
  PVG attach/poll/window API.
- [`devices/pvg_lite.h/.c`](/workspaces/iDream/devices/pvg_lite.c):
  `HvPvgLite`; guest command rings, display state, task memory, Metal
  handoff, GPU frame capture.
- [`devices/pvg_metal.m`](/workspaces/iDream/devices/pvg_metal.m):
  `HvObject`, `HvReplay`, `HvContext`; Metal command decoding/replay,
  texture/buffer mapping, screen presentation.
- [`devices/pvg_mac.m`](/workspaces/iDream/devices/pvg_mac.m):
  macOS ParavirtualizedGraphics.framework integration.
- [`devices/pvg_page_runs.h`](/workspaces/iDream/devices/pvg_page_runs.h):
  page-run remap helper.
- [`devices/pvg_command_copy.h`](/workspaces/iDream/devices/pvg_command_copy.h):
  command copy helper.
- [`devices/pvg_object_table.h`](/workspaces/iDream/devices/pvg_object_table.h):
  object table.
- [`devices/metallib.h/.c`](/workspaces/iDream/devices/metallib.c):
  Metal library handling.

**Current pipeline:** CPU poll invokes `hv_pvg_lite_poll`; guest command
rings are decoded by `HvReplay`; mapped guest pages are remapped through
`vm_remap`; frames are presented to `CAMetalLayer` or captured as BGRA.

## 8. `tools` and Supporting Files

- [`tools/henge-agent.m`](/workspaces/iDream/tools/henge-agent.m):
  macOS helper for clipboard/shared folder.
- [`tools/hvsparse_main.c`](/workspaces/iDream/tools/hvsparse_main.c):
  sparse-file utility.
- [`tools/build_ios_restore.sh`](/workspaces/iDream/tools/build_ios_restore.sh):
  restore-stack build.
- [`tools/export_ios.sh`](/workspaces/iDream/tools/export_ios.sh):
  iOS export.
- [`tools/update-source.py`](/workspaces/iDream/tools/update-source.py):
  source update helper.
- [`tools/colorprobe/*`](/workspaces/iDream/tools/colorprobe):
  display/color probe.
- [`tools/phone_ssd/*`](/workspaces/iDream/tools/phone_ssd):
  iPhone phone-storage/APFS tooling.
- [`tools/measure_app_window.sh`](/workspaces/iDream/tools/measure_app_window.sh),
  [`tools/measure_system.sh`](/workspaces/iDream/tools/measure_system.sh):
  profiling helpers.

## 9. Tests

The test suite is organized around the same subsystem boundaries:

- Core/JIT/MMU: `tests/test_classify.c`, `test_jit.c`, `test_jit_region.c`,
  `test_mmu.c`, `test_mem.c`, `test_exc.c`, `test_bench.c`.
- Devices: `tests/test_devices.c`, `test_input_delivery.c`,
  `test_pvg_lifecycle.m`, `test_pvg_page_runs.c`.
- Host: `tests/test_dt_fixup.c`, `tests/test_vm_lifecycle.c`,
  `test_shutdown.c`, `test_dns_lifecycle.c`, `test_ipsw_validation.c`.
- Swift/UI: `tests/test_*swift`, including RAM budget, hardware identity,
  Sill controls, external storage, engine tuning, session power, and
  localized UI.
- Packaging: `tests/test_ipa_packaging.sh`, `test_bitrise_ipa_archive.sh`,
  `test_phone_*`.

## 10. Cross-Subsystem Dependency Matrix

| Caller | Callee | Boundary/data |
|---|---|---|
| Swift UI | `henge-vm.c` | C ABI, `HvVmConfig` values, callbacks/status |
| `henge-vm.c` | `host/vm.c` | VM lifecycle, CPU threads, display, input |
| `host/vm.c` | `core/machine.c` | JIT region, machine, CPU state, statistics |
| `host/vm.c` | `devices/vmapple.c` | board construction and RAM/ROM |
| `core/dispatch.c` | `core/translate.c` | block lookup/emission/placement |
| `core/translate.c` | `core/mmu.c` | TLB fast paths and page mappings |
| `core/mmu.c` | `core/machine.h` | RAM/page metadata and per-CPU caches |
| `devices/vmapple.c` | `devices/*` | GIC, PCIe, virtio, xHCI, PVG |
| `devices/pvg_lite.c` | `devices/pvg_metal.m` | guest command/task memory to Metal replay |
| `host/dt_fixup.c` | guest RAM | in-place FDT/ADT identity patch |
| `ios/Henge/Native/henge-ios-jit.c` | `host/jit_region.c` | dual mapping attached to `HvJitRegion` |
| `host/snapshot.c` | `core/machine.h`, devices | CPU/RAM/device state persistence |

## 11. Integration Guardrails

1. Preserve `HV_MAX_CPUS=8`; do not assume the stock 4-CPU default.
2. Preserve iDream's persistent identity fields and their Swift/UI editing
   surface.
3. Preserve the high-room hold/release and `ram.tmp` memory strategy.
4. Preserve entitlement runtime checks and personal-team fallback.
5. Preserve Sill/Trackpad and Magic Keyboard input behavior.
6. Preserve the iOS JIT helper and dual-mapping ownership model.
7. Preserve instant resume/snapshot and external-storage safety.
8. When integrating blkdev9 changes, add a separate compatibility layer rather
   than replacing iDream's custom identity, memory, or input APIs.
