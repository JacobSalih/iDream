# Forensic Diff: `blkdev9` versus `iDream`

## Scope and Baseline

- **Optimized fork:** `/workspaces/blkdev9`, HEAD `6a6d31e78a80ff0ede1cf3d01c97ec86468e9bb6` (the
  `_blkdev9` directory mirrors it).
- **Target:** `/workspaces/iDream`, HEAD `623e7045e150006354978d288378e6d0d4745937`.
- **Stock comparison:** iDream's initial commit `619e34a` is the repository's
  stock-Henge-0.3 baseline. iDream's later commits add the custom features
  documented in `MAP_IDREAM.md`.
- **Method:** targeted source inspection plus `git log`/`git diff`; no
  `blkdev9` changes were applied.

The fork has a substantially different architecture: it adds persistent
translation plans, 15-bit TLBs, a JIT ring, account compatibility hooks,
platform identity, native touch, and a dedicated display refresh thread.
These changes are not safe as a bulk cherry-pick. They must be integrated in
dependency order and tested against iDream's 8-CPU, memory-resizer,
hardware-spoofing, Sill input, entitlement, and instant-resume features.

## 1. Apple ID / iCloud / App Store Account Compatibility

### Source implementation

**Files and symbols**

- `host/legacy_vmm.c`
  - `LegacyKernel`
  - `verified_kernel`
  - `legacy_apply`
  - `hv_legacy_vmm_handle`
  - `hv_legacy_vmm_configure`
- `host/legacy_vmm_policy.c`
  - `hv_legacy_vmm_process_name_at`
  - `hv_legacy_vmm_process`
  - `hv_legacy_vmm_process_at`
- `host/legacy_vmm.h`
  - `HV_LEGACY_PROC_COMM`
  - `hv_legacy_vmm_match`
  - `hv_legacy_vmm_process_*`
- `core/translate.c`
  - `hv_translate_emit` emits a compatibility helper at the matched CSET.
- `core/dispatch.c`
  - `helper` invokes `m->compat_apply`.
- `core/machine.h`
  - `HvMachine.compat_match`, `compat_apply`, `compat_pc`,
    `compat_proc_comm`.
- `host/vm.c`
  - `hv_vm_create` calls `hv_legacy_vmm_configure`.
- `Makefile`, `ios/project.yml`/`ios/Henge/Native/henge-vm.c`
  - link `host/legacy_vmm.c` and `host/legacy_vmm_policy.c`.

**Exact hook**

The matcher requires a 26-instruction XNU handler shape. The important
instruction is:

```text
0x1a9f07e8   CSET w8, NE
```

It appears after `CMP w8, #0`, and the translator replaces only that
instruction's result. `legacy_apply` reads `NZCV.Z`:

```c
unsigned result = (c->nzcv & (1u << 30)) == 0;
```

If the current EL1 process is policy-listed, it writes `c->x[8] = 0`;
otherwise it restores the genuine result. The guest's RAM, kernel files,
SIP, boot policy, and Apple private flags are not modified.

The handler's `ADRP`/`ADD` pair is decoded to resolve `"vmm-present"` from
guest kernel memory. The exact key text is checked. This prevents applying
the hook to an unrelated sysctl handler.

**Hardcoded Darwin profiles**

| Release/build | Exact Darwin string | Version delta | `proc_comm` |
|---|---|---:|---:|
| macOS 15.6.1 / 24G90 | `Darwin Kernel Version 24.6.0: Mon Jul 14 11:30:18 PDT 2025; root:xnu-11417.140.69~1/RELEASE_ARM64_VMAPPLE` | `0x138e9c3` | `0x5cc` |
| macOS 26.6.2 / 25G83 | `Darwin Kernel Version 25.6.0: Fri Jul 31 19:16:43 PDT 2026; root:xnu-12377.161.14~5/RELEASE_ARM64_VMAPPLE` | `0x325715f` | `0x5cc` |
| macOS 27.2 / 26B123 | `Darwin Kernel Version 27.2.0: Wed Oct 14 23:44:09 PDT 2026; root:xnu-13432.41.4~25/RELEASE_ARM64_VMAPPLE` | `0x354895f` | `0x5bc` |

`version_delta` is the distance from the instruction's handler base to the
kernel version string. `proc_comm` is the offset from the `proc` object to
the adjacent `command_t[17]` and `proc_name_t[33]` fields.

**Policy**

The policy deliberately includes Apple account/activation/cloud/store
callers such as `akd`, `accountsd`, `appleaccountd`, `amsaccountsd`,
`storeaccountd`, `appstoreagent`, `storekitd`, `mobileactivationd`,
`cloudd`, `bird`, `CloudKeychainProxy`, `securityd`, `secd`, `Messages`,
and `FaceTime`. General callers such as `sysctl` retain the truthful answer.

**Target in iDream**

- `core/machine.h`: add compatibility callback fields and proc offset.
- `core/translate.c`: recognize and emit the compatibility helper.
- `core/dispatch.c`: call the compatibility callback.
- `host/vm.c`: configure it during VM creation.
- `host/vm.h`/`ios/Henge/Native/henge-vm.c`: no public API is required,
  but the host build must link the files.
- `Makefile`: add objects for Mac and iOS builds.
- `tests/test_legacy_vmm.c` in blkdev9 is the corresponding test to port.

**Adapting to macOS 15/26/27**

For a new build, all of the following are required:

1. Capture the exact Darwin version string from the target kernel.
2. Disassemble the `vmm-present` handler and verify the 26-instruction
   shape, including the `ADRP`/`ADD` key resolution.
3. Compute the exact PC-to-version-string delta.
4. Locate `proc->p_comm`/`proc_name` and prove the offset and adjacency.
5. Add a profile only after testing the policy with the actual process
   names.
6. Refuse unknown builds; do not fall back to a heuristic or a generic
   offset.

**Conflicts with iDream**

- iDream has no compatibility callback in its translator and no
  `legacy_vmm` build objects.
- iDream's custom Apple-ID/Anisette flow in `MoreRamManager.swift` may
  invoke account services; the policy must be ported without changing the
  iDream identity fields or the MoreRam credential flow.
- The hook is intentionally tied to exact kernel builds. iDream's
  model/serial spoofing does not make it safe for a new Darwin build.
- This change must be integrated with iDream's current
  `HvMachine`/`HvCpu` layout and translator JIT metadata.

**Relevant commits:** `6d8693d`, `108d6fb`.

## 2. Persistent Translation Cache and Spill File

### Source implementation

**Files and symbols**

- `core/trans_cache.h`
  - `HvTransCacheEntry`, `HvTransCachePlan`, `HvTransCache`,
    `HvTransSpill`
  - `HV_TRANS_CACHE_MAGIC`, `HV_TRANS_CACHE_VERSION=5`,
    `HV_TRANS_CACHE_FORMAT`
  - `hv_trans_cache_init`, `hv_trans_cache_free`,
    `hv_trans_cache_add_plan`, `hv_trans_cache_find`,
    `hv_trans_cache_hash`, `hv_trans_cache_fingerprint`,
    `hv_trans_cache_dump`, `hv_trans_cache_load`,
    `hv_trans_cache_spill`, `hv_trans_cache_spill_plan`,
    `hv_trans_cache_spill_replay`
- `core/trans_cache.c`
  - `make_room_locked`, `parse_plan`, `spill_add`, `spill_find`,
    `spill_sync`, `hv_trans_cache_dump`, `hv_trans_cache_load`,
    `hv_trans_cache_spill`
- `core/translate.c`
  - `hv_translate_emit`, `hv_translate_place`,
    `hv_translate_emitter_stamp`, `record_plan`, `replay_plan`
- `core/dispatch.c`
  - `lookup` checks the cache before decoding and records a plan after
    placement.
- `core/machine.c`
  - initializes/frees `HvMachine.trans_cache`; sets the emitter
    fingerprint.
- `host/vm.c`
  - starts/stops cache saver and saves on background/teardown.
- `docs/trans-cache.md`
  - format and lifecycle documentation.
- `tests/test_trans_cache.c`
  - cache/spill validation tests.

**What is stored**

The cache stores emitted plans, not only block metadata:

- hot and cold translated words;
- literal pool values;
- cross-part branches;
- chainable exits and their flags;
- guest VA/PA, flags, guest-byte FNV-1a hash, instruction count;
- pool pointer classifications.

The pool stores host pointers as offsets into a `HvRam` region. The
placement pass turns those offsets back into host addresses. The cache
never stores a run-specific slot address.

**Fingerprint and validation**

`hv_trans_cache_fingerprint` hashes:

- `HV_TRANS_CACHE_FORMAT`/version;
- every `HV_K_*` knob;
- emitter stamp from `core/translate.c`;
- machine/emitter extras supplied by the caller.

The cache is rejected as a whole if the fingerprint differs. Each entry is
also checked against the exact guest bytes by `hv_trans_cache_hash`, which
is FNV-1a over the block's instruction bytes.

**`tmp.cache` and `MAP_PRIVATE`**

- `hv_trans_cache_dump` writes `<path>.tmp`, then `rename`s it over the
  final path.
- `hv_trans_cache_load` validates the exact file length and every plan.
- If the file is at least the configured arena size, plans are mapped with
  `MAP_PRIVATE`; the arena is a view of the file, not a heap copy.
- Pages changed by compaction are copied by `MAP_PRIVATE`; untouched pages
  remain file-backed and fault in only as replay requests them.
- A smaller cache is read into the configured arena.

**Spill file**

`HV_TRANS_CACHE` plus `.spill` is a fixed-size `MAP_SHARED` ring:

- default 256 MiB, minimum 8 MiB, capped at 4 GiB;
- header, open-addressed directory, and records;
- records contain key/hash/flags/length/plan;
- directory stamps prevent stale offsets from returning a overwritten plan;
- every plan evicted from the arena is appended, not only replayed plans;
- `record_plan` gates recording to avoid a 100K-plan/s write storm;
- `msync(..., MS_ASYNC)` writes batches rather than every plan;
- a reopened spill continues at the header's published ring position.

**Background saving**

- `host/vm.c` has a periodic cache saver (300 s).
- the app/background path invokes the same save.
- `hv_trans_cache_dump` snapshots entries and arena under the cache lock,
  releases the lock, and writes outside the translation path.
- teardown closes the cache and spill only after CPU/device workers stop.

**Target in iDream**

- Add `core/trans_cache.c/.h` to `CORE` and `IOS_SRC`.
- Add `HvTransCache trans_cache` and cache lifecycle to
  `core/machine.h`/`core/machine.c`.
- Integrate `record_plan` and `replay_plan` with
  `core/dispatch.c::lookup`.
- Extend `core/translate.c::hv_translate_emit` and
  `hv_translate_place` to emit/restore plans.
- Add save-thread lifecycle to `host/vm.c`.
- Add cache environment handling to `ios/Henge/EngineTuning.swift` or
  the native bridge as appropriate.
- Port `tests/test_trans_cache.c`.

**Conflicts with iDream**

- iDream's JIT region currently flushes the whole cache; translation-cache
  entries must not outlive a JIT generation or a changed emitter.
- iDream's compact-JIT-metadata mode changes metadata layout and must be
  included in the fingerprint.
- iDream's instant-resume snapshot is a separate format; cache save must
  not block, mutate, or replace snapshot state.
- iDream's `HV_RAM_FILE` and no-footprint backing alter host pointers,
  which is why the plan format stores offsets rather than pointers.
- The cache must be disabled or invalidated when iDream changes its
  custom instruction-emission knobs.

**Relevant commits:** `48011b3`, `dbf9536`, `8f0eca1`, `4dd4fb3`,
`884f063`, `7195b32`, `ca61f92`, `f65c1ab`, `5c82f48`.

## 3. MMU, TLB, JIT Eviction, and macOS 27 Optimizations

### 3.1 15-bit TLB and fill-list wrap-around

**Source files and symbols**

- `core/cpu.h`
  - `HV_TLB_BITS=15`
  - `HV_TLB_SIZE=32768`
  - `HV_CPU_RET_TAB=0x401000`
  - `user_fills`, `kernel_fills` changed to `uint32_t`
- `core/machine.h`
  - `HV_WHINT_BITS=21`
- `core/mmu.c`
  - `tlb_fill`, `hv_tlb_flush`, `hv_tlb_flush_user`,
    `hv_tlb_flush_kernel_range`, `hv_tlb_flush_user_range`,
    `hv_tlb_stash_drop`
- `core/translate.c`
  - TLB slot/index encodings and return-table offset.
- `host/enter.S`
  - any direct TLB/CPU layout offsets.
- `tests/test_mmu.c`, `tests/bench_tlbi_range.c`,
  `tests/bench_tlbi_fanout.c`

**Behavior**

The source widens TLB indices from 14 to 15 bits, giving 32,768 entries per
EL and a 512 MiB working set. The old 16-bit fill lists could wrap at
65,536 entries and become indistinguishable from a small fill count. The
source changes `user_fills` and `kernel_fills` to 32-bit slot numbers and
uses an overflow sentinel.

`HV_KERNEL_FILLS` and `HV_USER_FILLS` now hold whole 17-bit TLB codes:

```text
slot = table << HV_TLB_BITS | index
```

This is why the 16-bit value was insufficient once the TLB grew.

**Target in iDream**

- `core/cpu.h`: change `HV_TLB_BITS`, `HV_TLB_SIZE`, return-table offset,
  fill-list types and static assertions.
- `core/mmu.c`: update fill-list insert/overflow/clear logic.
- `core/translate.c`: update TLB index extraction and table offsets.
- `host/enter.S`: update any CPU/TLB offsets.
- `core/machine.h`: update write-hint widths.
- Tests and benchmarks.

**Conflict**

This is ABI/layout-sensitive. It changes `sizeof(HvCpu)`, translated-code
offset constants, `HvCpu` static assertions, cache allocation, and stack
size. iDream's 8-CPU test fixtures and `HvCpu` copies must be rebuilt
together. A partial port will create invalid TLB addresses or a corrupted
return table.

**Relevant commits:** `ce6776b`, `02c8f7e`.

### 3.2 Large-range TLB invalidation

**Source files and symbols**

- `core/mmu.c`
  - `hv_tlb_flush_user_range`
  - `hv_tlb_flush_kernel_range`
  - `hv_tlbi_drop_remote_range`
- `core/machine.h`
  - `HV_RANGE_DROP`
- `core/dispatch.c`
  - range TLBI request handling.
- `tests/bench_tlbi_range.c`

**Behavior**

The source avoids a whole-TLB scan for large ranges by charging each
range's own fill-list entries. A range flush drops only entries in the
range and the corresponding cached targets. Kernel ranges use fill lists
unless they overflow.

**Target in iDream**

- `core/mmu.c` and `core/sysreg.c` TLBI dispatch.
- `core/machine.h` knob definitions.
- `core/cpu.h` fill-list storage.
- `tests/bench_tlbi_range.c`.

**Conflict**

iDream's current range-drop policy and TLB statistics are coupled to
16-bit fill slots. Integrate it together with the 15-bit TLB change.

**Relevant commit:** `994682a`.

### 3.3 `HV_SMC_FINE`

**Source files and symbols**

- `core/machine.c`
  - `hv_invalidate_code`
- `core/machine.h`
  - `HvBlock` instruction/byte range metadata
- `core/translate.c`
  - records instruction-bearing ranges
- `core/dispatch.c`
  - cache drop and JIT invalidation.
- `tests/test_mmu.c`, `tests/test_jit.c`

**Behavior**

The source tracks 256-byte granular self-modifying-code regions. A guest
write to a code page invalidates only blocks whose instruction range
overlaps the write, instead of all blocks in the page. The JIT cache
therefore retains unrelated translations.

**Target in iDream**

- `core/machine.h`: add per-block range metadata.
- `core/translate.c`: calculate/record ranges.
- `core/machine.c::hv_invalidate_code`: filter by range.
- `core/dispatch.c`: preserve block lookup semantics.
- Tests around SMC invalidation.

**Conflict**

This changes `HvBlock` size and invalidation behavior. It must be aligned
with iDream's page-generation and branch-chain invalidation, otherwise a
block that is not invalidated can execute stale code.

**Relevant commit:** `2e50e29`.

### 3.4 `HV_REVIVE`

**Source files and symbols**

- `core/machine.h`
  - `HvBlock` instruction sum/state
- `core/machine.c`
  - `hv_invalidate_code`
- `core/dispatch.c`
  - stale-block lookup and revive
- `core/translate.c`
  - instruction-sum computation

**Behavior**

When `HV_REVIVE` is enabled, a stale block whose guest instructions did not
change can be restored instead of retranslated. The source verifies the
instruction sum before reusing the old block. It is off by default.

**Target in iDream**

- `core/machine.h`, `core/machine.c`, `core/dispatch.c`,
  `core/translate.c`.
- Add tests that prove changed code is never revived.

**Conflict**

This depends on block metadata and the page-generation protocol. It must
not be enabled on iDream until the persistent translation cache and SMC
granularity are stable.

**Relevant commit:** `e758c79`.

### 3.5 Non-blocking JIT ring eviction

**Source files and symbols**

- `core/machine.h`
  - JIT ring/segment metadata, exit ownership bitmaps
- `core/machine.c`
  - `evict_unchain`
  - `hv_jit_evict`/ring segment management
- `core/dispatch.c`
  - evicts while CPUs run, uses `trylock`
- `core/translate.c`
  - exit-slot ownership and segment placement
- `host/jit_region.c`
  - region/segment support

**Behavior**

The source converts the JIT cache into eight segments. Eviction removes one
segment instead of flushing every block. `evict_unchain` runs in slices:

- the guest continues while exit chains are inspected;
- `pthread_mutex_trylock` avoids blocking translation;
- chain segments owned by the evicted segment can be ignored;
- only slot reclamation requires stop-the-world;
- `HV_EVICT_OWN` retains exits owned by the segment until their drain.

The source also avoids chaining an exit across ring segments where that
would create excessive unchain work.

**Target in iDream**

- `core/machine.h`, `core/machine.c`, `core/dispatch.c`,
  `core/translate.c`, `host/jit_region.c`.
- Rework `hv_flush_blocks` and JIT metadata allocation.
- Port ring eviction tests and stats.

**Conflict**

iDream's JIT metadata and full-flush model are tightly coupled. A partial
ring port would leave stale `HvBlock`/slot pointers or flush the cache
unnecessarily. iDream's compact-JIT-metadata option must be preserved.

**Relevant commits:** `c537e4e`, `693894e`, `edbaede`, `3612032`,
`d4f6c1a`, `3e61bfd`, `d5b20ce`, `b5546d1`.

### 3.6 TTBR0 and GIC fast paths

**Source files and symbols**

- `core/translate.c`
  - direct TTBR0/CONTEXTIDR/DCZID cases
  - fast SCTLR/TTBR1 handling
- `core/sysreg.c`
  - `hv_sysreg_mrs`, `hv_sysreg_msr`
- `core/dispatch.c`
  - fast resume and timer tick decoupling
- `devices/gicv3.c`
  - `icc_read_body`/`icc_write_body` fast checks

**Behavior**

The translator answers common TTBR0, CONTEXTIDR, DCZID, SCTLR and TTBR1
system-register reads/writes inline. `icc_read_body` immediately returns
`SPURIOUS` when no IRQ/FIQ line is asserted and bypasses the GIC lock for
spurious EOIs whose INTID is out of range.

**Target in iDream**

- `core/translate.c`, `core/sysreg.c`, `core/dispatch.c`,
  `devices/gicv3.c`.
- In particular, iDream's `devices/gicv3.c` `icc_read_body` currently
  takes the GIC lock for every IAR read.

**Conflict**

Low-to-medium risk. TTBR0 fast paths must keep iDream's process-switch
TLB stash and ASID logic intact. The GIC fast path is isolated and can be
ported first.

**Relevant commits:** `90ba474`, `6f75c3a`, `8b07357`.

## 4. Metal Graphics and Display Pipeline

### 4.1 Dedicated refresh timer

**Source files and symbols**

- `host/vm.c`
  - refresh thread, `refresh_due`, `machine_running`
- `devices/pvg_lite.c`
  - `hv_pvg_lite_poll`, `hv_pvg_lite_vblank`
- `devices/pvg_lite.h`
  - `HvPvgLite.vblanks`
- `core/machine.c`
  - timer/thread coordination

**Behavior**

The source removes display refresh from the guest CPU's poll path. A
dedicated thread sleeps until the next due time and posts the vblank.
The source keeps the refresh series stable when a poll arrives late:

- timestamp `+68` is the time the refresh actually happened;
- the next deadline is based on that timestamp, not an old scheduled
  timestamp;
- a late poll does not jump the guest's refresh clock.

**Target in iDream**

- `host/vm.c`: add refresh-thread lifecycle and stop/join ordering.
- `devices/pvg_lite.c`: expose vblank due/publish helpers.
- `devices/pvg_lite.h`: add refresh state.
- `core/machine.c`/`host/vm.c`: synchronization with CPU threads.

**Conflict**

The thread must stop before `HvPvgLite`/RAM teardown. iDream's
`board_poll` currently runs PVG polling on CPU 0 and its
`hv_vm_gpu_frames` path is used to stop DT fixup. The integration must
retain that behavior while moving only the timing loop.

**Relevant commits:** `55840e6`, `65af14b`, `2d3abe1`, `8211fd2`,
`ddba6a5`, `3c98155`.

### 4.2 16-byte row alignment and private copies

**Source files and symbols**

- `devices/pvg_metal.m`
  - `linear_texture_fits`
  - `makeLinearTexture`
  - private texture copy helpers
  - surface/private-copy synchronization
- `devices/pvg_lite.c`
  - guest surface layout and page map

**Behavior**

Metal rejects or corrupts linear textures whose row stride is not aligned
to the device's minimum alignment. The source detects guest rows that use
the 16-byte alignment convention and creates a private texture copy,
instead of trying to make a Metal linear texture over the guest buffer.
It keeps the private copy current when either guest memory or GPU output
changes.

This fixes purple/rainbow artifacts seen with surfaces whose row pitch is
valid for the guest but not for the host Metal API.

**Target in iDream**

- `devices/pvg_metal.m::linear_texture_fits` and texture creation.
- `devices/pvg_lite.c` surface layout metadata.
- `devices/pvg.h`/`pvg_lite.h` if copy state must be exposed.

**Conflict**

iDream already has private texture/surface machinery, but it lacks the
specific 16-byte alignment fallback and bidirectional freshness tracking.
Do not overwrite iDream's existing `HvObject`/`HvReplay` fields without
merging the source's state machine.

**Relevant commits:** `0d2cb9b`, `899c5ab`, `c54ded7`, `cee6404`,
`0b098ee`, `f2bc3f0`, `00a3510`, `d858004`.

### 4.3 `map_surface_pages` and coalesced `vm_remap`

**Source files and symbols**

- `devices/pvg_metal.m`
  - `map_surface_pages`
  - `map_pages`
  - `refresh_pages`
- `devices/pvg_page_runs.h`
  - `hv_pvg_queue_page`, `hv_pvg_flush_run`
- `devices/pvg_lite.c`
  - `hv_pvg_lite_task_pages`
- `core/machine.c`
  - guest physical page lookup

**Behavior**

The source reads a surface's own page-table entries and maps the
resulting guest pages in runs. `hv_pvg_queue_page` accumulates adjacent
page mappings and `hv_pvg_flush_run` performs one coalesced `vm_remap`
call. A 16+ run path may remap concurrently.

The critical fix is that surface entries are `(physical_page >> 12,
present_bit)`, not task-memory page-table indices. Mapping a surface entry
as a task page produces 4x address corruption.

**Target in iDream**

- `devices/pvg_metal.m::map_pages`/`refresh_pages`.
- `devices/pvg_page_runs.h`.
- `devices/pvg_lite.c::hv_pvg_lite_task_pages`.
- `tests/test_pvg_page_runs.c` and `test_pvg_lifecycle.m`.

**Conflict**

iDream's `pvg_page_runs.h` is a simpler helper. Porting only the
`vm_remap` batching without the surface-entry interpretation will
preserve the wrong address model. The source's `map_surface_pages`
must be integrated separately from task-memory buffer mapping.

**Relevant commits:** `c152772`, `6a70e05`, `c48bc0a`, `c6879b0`,
`ef5952a`.

### 4.4 Other graphics fixes

- Pipeline binary archive cache across launches:
  `pvg_metal.m`, `HvReplay`, `0862d8e`, `1b53447`.
- Multi-plane surface guest-page synchronization:
  `pvg_metal.m`, `pvg_lite.c`, `c436875`.
- Large surface page-table handling:
  `pvg_metal.m`, `pvg_lite.c`, `25336de`, `dec0413`.
- Surface unmap ordering and GPU completion:
  `pvg_metal.m`, `bcf5983`.
- Deleted-task object cleanup:
  `pvg_metal.m`, `5ff66fb`.
- `MTLTextureSwizzle`/pipeline failure guards:
  `pvg_metal.m`.

**Target/conflict:** all target `devices/pvg_metal.m`,
`devices/pvg_lite.c`, and `devices/pvg_lite.h`. These changes are
interdependent with iDream's existing PVG object table and command copy
helpers.

## 5. Hardware Identity and Device Tree

### 5.1 Platform model

**Source files and symbols**

- `devices/platform.c`
  - `mix`, `serial_value`, `hv_platform_mac_from_ecid`,
    `hv_platform_from_ecid`, `hv_platform_model`,
    `hv_platform_uuid_text`
- `devices/platform.h`
  - `HvPlatformId`
- `devices/serial.c/.h`
  - `hv_serial_from_ecid`
- `devices/cfg.c`
  - consumes `HvPlatformId.serial`, `soc_name`
- `host/dt_fixup.c`
  - consumes model, product name, MLB, UUID, ROM, model number
- `host/vm.c`
  - creates platform identity from ECID
- `ios/Henge/Native/henge-vm.c`
  - receives selected model and identity

**Behavior**

The source creates one coherent identity:

- ECID-derived desktop profile: `iMac21,1`, `Mac13,1`, or `Macmini9,1`;
- optional chosen profile: `Mac17,13` / `MacBook Pro 14-inch`;
- ten-character serial;
- 17-character MLB;
- version-4-shaped UUID;
- ECID-derived Apple OUI NIC MAC;
- model number;
- same ROM and NIC address.

**MLB checksum**

The source uses Apple's 34-character alphabet, excluding I/O. It copies
the first five characters from the serial, derives eleven characters from
the ECID, then solves the seventeenth character:

```text
sum += value * (index is odd ? 3 : 1)
check = alphabet[(34 - sum % 34) % 34]
```

**Target in iDream**

- `ios/Henge/VirtualMac.swift::MacHardwareIdentity.generateMLB`
- `ios/Henge/MacSettingsView.swift` identity editor
- `devices/cfg.c::VMAppleCfg.mlb`
- `host/dt_fixup.c` identity patching
- `host/vm.c`/`ios/Henge/Native/henge-vm.c` identity transfer
- `host/snapshot.c` identity fingerprint

**Conflict**

iDream already has a richer, user-editable persisted identity and
non-checksummed MLB generator. Replacing it with `platform.c` wholesale
would discard iDream's UI and custom presets. The integration should
preserve iDream fields and add checksum validation/generation as a
compatibility helper.

**Relevant commits:** `6c25799`, `b7dcdcd`, `4440247`, `75ca52c`,
`f1298c6`, `267c937`.

### 5.2 Boot-args-less ADT patching

**Source files and symbols**

- `host/dt_fixup.c`
  - `adt_walk`
  - `hv_dt_fixup_blob`
  - `hv_dt_fixup_start`
  - `hv_dt_fixup_tree`
  - `find_boot_args_tree`
  - `find_by_string`
  - `patch_*_in_place`
  - `scan_pass`
  - `hv_dt_fixup_poll`
- `host/dt_fixup.h`
- `host/vm.c`
  - `board_poll`/DT thread lifecycle

**Behavior**

The source patches ADT trees without relying on `boot_args`:

1. resolve a tree from exact `boot_args` pointers when present;
2. scan 4 KiB-aligned RAM for FDT magic and ADT headers;
3. find the stock identity strings and walk backward to their tree;
4. parse/patch the whole ADT in place;
5. patch a short serial slot safely without leaving unterminated data;
6. patch `target-type` from the selected model.

The source also serializes the scan against restart teardown using
`scan_busy`, and waits for the scan to finish before freeing guest RAM.

**Target in iDream**

- `host/dt_fixup.c` all of the above.
- `host/dt_fixup.h` lifecycle API.
- `host/vm.c::board_poll`, `hv_vm_create`, `hv_vm_destroy`.
- `tests/test_dt_fixup.c`.

**Conflict**

iDream's `dt_fixup.c` already patches model/name/MLB and has custom
in-place functions. A merge must retain iDream's configurable identity
fields and avoid replacing them with ECID-only defaults.

**Relevant commits:** `dfb7b57`, `8d91e51`, `71f019e`, `6dbac09`,
`eb59e53`.

### 5.3 Resume identity

**Source files and symbols**

- `host/snapshot.c`
  - snapshot identity/fingerprint
- `host/vm.c`
  - resume validation
- `ios/Henge/InstantResume.swift`
- `ios/Henge/Native/henge-vm.c`

**Behavior**

The source refuses resume unless the saved machine's identity matches.

**Target in iDream**

- `host/snapshot.c::fingerprint`
- `ios/Henge/InstantResume.swift`
- `ios/Henge/Native/henge-vm.c`
- `ios/Henge/VirtualMac.swift`

**Conflict**

iDream's identity has more fields than the source: serial, MLB, MAC,
board ID, model, chip, ECID. iDream's fingerprint must include all
persistent fields; otherwise a save can resume under a different custom
identity.

**Relevant commit:** `83c92b9`.

## 6. Hidden Gems and Other Useful Fixes

### 6.1 Restart SIGSEGV and diagnostic flood caps

**Source files/functions**

- `host/dt_fixup.c::hv_dt_fixup_poll`, `scan_thread`,
  `hv_dt_fixup_stop`
- `host/vm.c::hv_vm_destroy`
- `core/exception.c::hv_raise_undef`
- `core/memop.c` unmapped-access logging

**Behavior**

- `scan_busy` prevents a restart from freeing RAM while a scan pass is
  active.
- `hv_dt_fixup_stop` joins/waits for the active pass.
- undefined instruction logging prints the first four full records, then
  once per `1 << 20`.
- unmapped-memory logging prints the first full record and a few more,
  then once per `1 << 20`.

**Target**

- `host/dt_fixup.c`, `host/vm.c`, `core/exception.c`, `core/memop.c`.

**Conflict**

Low risk. iDream must retain its existing diagnostics and custom identity
patching while adding the stop barrier and flood cap.

**Relevant commits:** `6dbac09`, `a2d4780`, `5431bf7`.

### 6.2 Native touch and USB xHCI descriptors

**Source files/functions**

- `host/native_touch.c/.h`
- `host/share.c`/`host/share.h`
- `devices/xhci.c`
  - descriptor arrays
  - `control`
  - `tp_register`, `tp_select`, `tp_build_report`
  - endpoint/TRB handling
- `devices/xhci.h`
  - `HV_XHCI_DEVICES`, touch report constants
- `ios/Henge/NativeTouchSession.swift`,
  `NativeTouchSurface.swift`
- `tools/henge-touch-agent.swift`
- `tools/native-touch/*`

**Behavior**

- Four USB ports: keyboard, Magic Trackpad/touchscreen, pointer, optional
  touchscreen.
- Endpoint-0 reply buffer grows from 512 to 2048 bytes.
- Full 675-byte port-2 digitizer descriptor is delivered across multiple
  data TRBs.
- Touch report is exactly 64 bytes: 4-byte prefix plus nine bytes per
  finger.
- Absolute pointer preserves the last coordinates across lifts.
- Setup has separate absent/setup timeouts and helper-only liveness.
- Touch setup survives panel/reset lifecycle changes.

**Target**

- `devices/xhci.c`, `devices/xhci.h`
- `host/vm.c`, `host/vm.h`
- `ios/Henge/Trackpad.swift`, `ios/Henge/SillTouchEngine.swift`,
  `ios/Henge/Hardware.swift`
- `ios/Henge/Native/henge-vm.c/.h`
- `ios/project.yml`, `Makefile`

**Conflict**

High. iDream has a three-device xHCI model and its own Sill input engine.
Porting native touch requires a helper/session transport and UI state
without replacing iDream's existing trackpad/direct-pointer modes.

**Relevant commits:** `2304af3`, `267e5e1`, `3f19bb4`, `91c642e`,
`eca5946`, `6a6d31e`.

### 6.3 `HV_AMX`

**Source files/functions**

- `core/amx.c`, `core/amx.h`
- `core/classify.c::hv_classify`
- `core/machine.c` host probe
- `core/translate.c` AMX emission
- `Makefile`

**Behavior**

`HV_AMX=1` probes host AMX under a SIGILL guard. It passes only
`AMX_SET`/`AMX_CLR`; all memory-addressing AMX instructions remain
undefined. SPTM `genter`/`gexit` remain undefined.

**Target**

- `core/classify.c`, `core/translate.c`, `core/machine.c`,
  `core/machine.h`, `Makefile`.

**Conflict**

Low risk, but the new instruction classification must be included in
the translation-cache fingerprint and tests.

**Relevant commit:** `8716d42`.

### 6.4 JIT cache ring and segment changes

**Source files/functions**

- `core/machine.h`, `core/machine.c`
- `core/dispatch.c`
- `core/translate.c`
- `host/jit_region.c`

**Behavior**

- 8-segment JIT ring;
- eviction drops only the oldest segment;
- exit slots are compacted;
- `HvCpu` is removed from the stack in some paths;
- `HV_JIT_SEGMENTS` controls segment behavior;
- `HV_CHAIN_SEG` controls cross-segment chaining.

**Target/conflict:** covered by the eviction section. iDream's 768 MiB
JIT and compact metadata need a deliberate migration.

**Relevant commits:** `d4f6c1a`, `3e61bfd`, `60a646c`, `a8b8396`,
`59c534d`.

### 6.5 Translation and branch optimization

**Source files/functions**

- `core/translate.c`
  - distant block links
  - exit alignment padding
  - grouped memory-access reuse
  - register reuse
- `core/dispatch.c`
  - branch retirement
- `core/machine.c`
  - exit slot metadata

**Behavior**

- Distant block links avoid host calls and returns.
- Exit alignment distributes branch targets.
- Grouped loads/stores reuse checked host addresses and guest registers.
- Branch retirement avoids unchanged instruction writes.
- `HV_EFFICIENCY` chooses a lower QoS class for idle work.

**Target/conflict:** `core/translate.c`, `core/dispatch.c`,
`core/machine.c`, `host/vm.c`. These changes depend on the JIT layout
and should be merged only after the ring/segment migration.

**Relevant commits:** `17de009`, `184d110`, `82d7706`, `eb6358e`,
`9513fb5`, `7140555`, `9ae2a1a`.

### 6.6 I/O and networking fixes

**Source files/functions**

- `devices/virtio_net.c`
  - RX batching and coalesced host wakes
- `host/net_slirp.c`
  - network wait and wake integration
- `devices/virtio_blk.c`
  - worker/barrier ordering
- `host/disk.c`
  - scatter/gather I/O

**Behavior**

- Virtio-net RX frames are batched.
- outgoing network wakes are coalesced.
- disk request timing and flush ordering are improved.
- block workers keep barriers ordered without a full device lock.

**Target/conflict:** iDream's `virtio_net.c`, `net_slirp.c`,
`virtio_blk.c`, `disk.c`. Low-to-medium risk, but verify iDream's
instant-resume and disk sync path.

**Relevant commits:** `f1a79cb`, `bd0013f`, `f1a79cb`.

### 6.7 PVG and Metal reliability fixes

- `pvg_metal.m`: live GPU buffer mapping validation without temporary
  page lists (`d55c6c3`).
- `pvg_metal.m`: surface page-table walk once per leaf (`ef5952a`).
- `pvg_metal.m`: `map_surface_pages` coalesced remap (`6a70e05`).
- `pvg_metal.m`: private-copy freshness and validity guards
  (`c54ded7`, `cee6404`, `0b098ee`, `f2bc3f0`, `00a3510`).
- `pvg_metal.m`: named dropped draws and failed pipelines
  (`32ab744`, `d858004`).
- `pvg_metal.m`: pipeline archive reuse (`0862d8e`, `1b53447`).
- `pvg_lite.c`: large-surface and unmap ordering fixes.

**Target/conflict:** all in `devices/pvg_metal.m`/`pvg_lite.c`.
They overlap iDream's existing object-table and command-copy changes,
so merge at the function level rather than by file replacement.

### 6.8 Secure Enclave/SEP

**Source files/functions**

- `devices/vmapple.c`
- `host/dt_fixup.c`
- `ios/Henge/EngineSettingsView.swift`
- `ios/Henge/EngineTuning.swift`

**Behavior**

The source adds an optional SEP mailbox/device-tree node and
`HV_SEP`/engine settings. The implementation is intentionally scoped to
the merge branch and later removed from main in one commit.

**Target/conflict**

Do not merge as a generic optimization. iDream's board and DT fixup
would need a complete SEP model and a policy decision. It is not a
required compatibility feature for the requested list.

**Relevant commits:** `191400e`, `4f31f12`, `a08d6ee`.

### 6.9 QoS and CPU scheduling

**Source files/functions**

- `host/vm.c::hv_vm_cpu_qos`
- `core/machine.c`
- `ios/Henge/EngineTuning.swift`

**Behavior**

- efficiency-core support while idle;
- foreground-load-aware CPU class;
- pointer/mouse activity can select a middle class;
- `HV_EFFICIENCY` controls idle policy.

**Target/conflict**

iDream already has `HV_QOS`, `pCoreQos`, and host thermal pressure.
Merge only after measuring iDream's 8-CPU and iPad scheduling behavior;
do not overwrite iDream's UI defaults.

**Relevant commits:** `a76e47e`, `a6a68be`, `f963809`, `151b478`,
`d935df2`.

### 6.10 Device and VM lifecycle fixes

- `host/vm.c`: timer thread parked when all guest CPUs are idle.
- `host/vm.c`: wake ordering after GIC lock.
- `devices/gicv3.c`: wake only sleeping CPUs.
- `devices/vmapple.c`: RTC and macOS 27 AVP register blocks.
- `host/snapshot.c`: stronger identity and state validation.
- `host/disk.c`: file-backed RAM and balloon behavior.

**Target/conflict:** preserve iDream's pause/save and no-footprint RAM
logic. Validate the changes with `test_vm_lifecycle`, `test_shutdown`,
and `test_pvg_lifecycle`.

### 6.11 Disk growth, sparse RAM, and disk I/O

**Source files/functions**

- `host/diskgrow.c`
  - disk expansion and sparse extent handling.
- `host/disk.c/.h`
  - `hv_disk_readv`, `hv_disk_writev`, `hv_disk_flush`,
    `hv_disk_open`, `hv_disk_close`.
- `host/vm.c`
  - RAM-file initialization and prefault.
- `devices/virtio_blk.c`
  - `seg_read`, `seg_write`, `handle`, `worker`.

**Behavior**

- `Make Disk Bigger` exposes the new space to macOS.
- sparse RAM is restored directly into guest pages.
- scattered disk buffers are read/written with one system call.
- disk writes return to host caching after measurements showed
  `F_NOCACHE` slowed normal work; installer writes remain uncached.
- virtio-blk request sizes, worker count, segment limits, and barrier
  ordering are tuned for first boot and large transfers.

**Target**

- `host/disk.c`, `host/disk.h`, `host/vm.c`, `devices/virtio_blk.c`,
  `ios/Henge/MacSettingsView.swift`, `ios/Henge/Machines.swift`,
  `ios/Henge/VirtualMac.swift`, `Makefile`.

**Conflict**

iDream already has disk expansion UI and external-storage safety. Port
the low-level grow/restore helpers only after preserving iDream's
portable-drive checks and snapshot disk identity.

**Relevant commits:** `8e0e50c`, `a8e89b3`, `16f2801`, `05c5b1d`,
`f4cf27c`, `3a3a244`, `8d5a0a8`, `4d190b9`, `c0119ad`.

### 6.12 Network waiting and packet handling

**Source files/functions**

- `host/net_wait.c/.h`
  - wait-for-network state and timeout handling.
- `host/net_slirp.c`
  - libslirp poll and wake handling.
- `devices/virtio_net.c`
  - TX/RX, interrupt flag handling, RX batching.

**Behavior**

- socket subscriptions are reused across steady waits.
- TCP segments are coalesced in negotiated guest receive buffers.
- the network driver's transmit interrupt flag is honored.
- network bytes and host CPU time are included in session samples.
- link-flap testing can take the link down for a controlled interval.

**Target**

- `host/net_slirp.c`, `host/net_slirp.h`, `host/dns_proxy.c`,
  `devices/virtio_net.c`, `host/vm.c`, `tests/test_dns_lifecycle.c`.

**Conflict**

Low-to-medium risk. iDream's DNS proxy and `HV_DNS_PROXY` knob must remain
compatible; do not let a network wait thread outlive `hv_net_detach`.

**Relevant commits:** `278585d`, `137a998`, `e3ffb1a`, `2974f76`,
`27066e5`, `f1a79cb`.

### 6.13 Audio and session pacing

**Source files/functions**

- `host/audio_mac.c`
  - audio server lifecycle and wake behavior.
- `devices/virtio_snd.c`
  - sound queue and interrupt handling.
- `host/vm.c`
  - CPU wake and timer scheduling.
- `ios/Henge/EngineTuning.swift`
  - audio-related setup commands.

**Behavior**

- the host audio server no longer stops guest CPUs.
- audio readiness wakes the virtual CPU.
- Sequoia audio setup/restore commands are type-aware.
- hardware scrolling is paced to avoid VM tracing overhead on iPad.

**Target**

- `host/audio_mac.c`, `devices/virtio_snd.c`, `host/vm.c`,
  `ios/Henge/SettingsView.swift`, `ios/Henge/EngineTuning.swift`.

**Conflict**

Low risk, but iDream's iOS audio and background lifecycle may have
different queue ownership. Validate with real audio and app suspension.

**Relevant commits:** `63ad043`, `410da51`, `6604139`, `15420a2`.

### 6.14 Virtqueue and DMA correctness

**Source files/functions**

- `devices/virtio.c`
  - queue-head tracking, avail-index/cycle acquire reads,
    queue-size validation.
- `devices/virtio_blk.c`
  - broken-chain completion.
- `devices/aes.c`
  - unsupported-operation reporting.
- `core/machine.c`
  - `hv_dma_written`.

**Behavior**

- taken heads are tracked so double/stray completions are detected.
- not-yet-written avail entries are retried.
- queue sizes and broken chains are reported instead of corrupting guest
  state.
- device DMA invalidates translated code in written guest pages.

**Target**

- `devices/virtio.c`, `devices/virtio_blk.c`, `devices/aes.c`,
  `core/machine.c`, `tests/test_devices.c`.

**Conflict**

Medium risk. iDream already has `hv_dma_written`; ensure the source's
queue-head tracking does not conflict with iDream's worker ring.

**Relevant commits:** `29783ea`, `88d661b`, `41305ae`, `b12c52f`,
`dd50b8e`, `f92756e`.

### 6.15 Exception and fault diagnostics

**Source files/functions**

- `core/exception.c`
  - `hv_raise_undef`, exception history.
- `core/memop.c`
  - unmapped access handling.
- `host/vm.c`
  - signal/JIT diagnostics.
- `core/machine.h`
  - per-CPU diagnostic histories.

**Behavior**

- the first fault records the translation regime, registers, and
  instructions.
- repeated unmapped accesses are counted, not logged.
- fault loops are capped before producing gigabytes of logs.
- per-CPU block and exception histories aid diagnosis.

**Target**

- `core/exception.c`, `core/memop.c`, `host/vm.c`,
  `core/machine.h`, `tests/test_exc.c`, `tests/test_mem.c`.

**Conflict**

Low risk, but iDream's existing signal diagnostics are extensive; preserve
the useful register/JIT dump and only cap repeated messages.

**Relevant commits:** `32b79d6`, `5431bf7`, `a2d4780`, `b83f118`.

## 7. Integration Order and Dependency Graph

1. **Safety first**
   - DT scan stop barrier and SIGSEGV fix.
   - resume identity completeness.
   - GIC fast path.
2. **MMU layout**
   - 15-bit TLB and 32-bit fill lists.
   - range invalidation.
   - TTBR0/TTBR1/SCTLR fast paths.
3. **JIT lifecycle**
   - SMC fine-grain invalidation.
   - ring/segment eviction.
   - HV_REVIVE after the ring is stable.
4. **Persistent cache**
   - `trans_cache` format, replay, spill, saver.
   - fingerprint includes iDream knobs and compact metadata.
5. **Graphics**
   - dedicated refresh thread.
   - private-copy alignment fallback.
   - surface page-run remap.
6. **Identity**
   - checksum MLB helper and coherent platform model.
   - preserve iDream's persisted UI fields.
   - boot-args-less ADT patching.
7. **Input**
   - native touch/xHCI only after Sill behavior is captured.
8. **Compatibility**
   - legacy VMM hook, exact Darwin profiles.
9. **Optional**
   - HV_AMX, QoS tuning, pipeline cache, SEP.

## 8. Conflict Matrix

| blkdev9 feature | iDream target | Main conflict |
|---|---|---|
| Legacy VMM | `core/*`, `host/vm.c`, Makefile | exact kernel profiles, no existing hook |
| Trans cache | `core/*`, `host/vm.c`, UI tuning | JIT layout and snapshot lifecycle |
| 15-bit TLB | `core/cpu.h`, `core/mmu.c`, `translate.c`, `enter.S` | ABI/layout break |
| SMC fine | `core/machine.h`, `core/machine.c` | block metadata and invalidation |
| REVIVE | `core/dispatch.c`, `core/translate.c` | stale-block correctness |
| Ring eviction | `core/machine.*`, `dispatch.c`, `translate.c` | full-flush/compact metadata |
| GIC fast path | `devices/gicv3.c` | low risk |
| Refresh thread | `host/vm.c`, `pvg_lite.c` | teardown ordering |
| 16-byte copy | `pvg_metal.m` | overlapping private-copy state |
| Surface remap | `pvg_metal.m`, `pvg_page_runs.h` | entry unit interpretation |
| Platform identity | `VirtualMac.swift`, `cfg.c`, `dt_fixup.c` | custom persisted identity |
| Boot-args-less DT | `host/dt_fixup.c` | custom in-place patchers |
| Native touch | `xhci.c`, Swift input, helper | replaces/extends 3-port model |
| AMX | `classify.c`, `translate.c` | cache fingerprint |
| Log caps | `exception.c`, `memop.c` | diagnostics behavior |

## 9. Verification Checklist for a Future Merge

- `make test` passes with the existing iDream tests.
- `make test-mmu`, `test-jit`, `test-devices`, `test-dt-fixup`,
  `test-vm-lifecycle`, `test-pvg-lifecycle`, `test-input-delivery`.
- iOS build succeeds with `make ios-lib` and `ios/project.yml`.
- 8 CPU configurations boot and resume.
- RAM file/no-footprint and high-room release still work.
- serial/MLB/MAC/model edits survive save, restore, and resume.
- Sill trackpad/direct-pointer, Magic Keyboard, and physical mouse still
  deliver input.
- Metal output has no purple/rainbow rows or stale private-copy artifacts.
- cache load/replay refuses mismatched fingerprints and corrupted plans.
- legacy VMM hook is accepted only on the exact hardcoded kernel builds.
