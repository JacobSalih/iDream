# iCloud/Apple-service surgical plan

**Basis:** current `iDream` HEAD `623e7045e150006354978d288378e6d0d4745937` and reference
`/workspaces/blkdev9` HEAD `6a6d31e78a80ff0ede1cf3d01c97ec86468e9bb6` (the checkout is
symlinked as `/workspaces/iDream/_blkdev9`). This plan deliberately excludes unrelated
features and only changes the Apple identity/account/activation path.

## 1. `legacy_vmm` (`kern.hv_vmm_present` Selective Spoofing) Wiring

### Forensic comparison

`iDream` has no compatibility fields or hook. Its `HvMachine` ends the device callbacks
and proceeds directly to `stop_pc`. `HV_MAX_CPUS` is 8 and `HvPerCpu percpu[8]` is
already in the structure; the compatibility fields must not be inserted between
`HvCpu *cpus[8]` and `HvPerCpu percpu[8]`, or inside any JIT metadata table.

The reference adds these exact fields after `icc_write`:

```diff
@@
     uint64_t (*icc_read)(struct HvMachine *m, HvCpu *cpu, uint32_t reg);
     void (*icc_write)(struct HvMachine *m, HvCpu *cpu, uint32_t reg, uint64_t v);

+    /* Account compatibility (host/legacy_vmm.c): the one instruction in XNU's
+       vmm-present sysctl handler whose answer account/activation/cloud processes
+       receive. Set before CPUs start and never changed while they run. */
+    int (*compat_match)(HvCpu *cpu, uint64_t pc);
+    void (*compat_apply)(HvCpu *cpu);
+    uint64_t compat_pc;          /* verified handler site, 0 until seen */
+    uint32_t compat_proc_comm;   /* kernel profile's proc command offset */
+
     uint64_t stop_pc;    /* tests: leave the dispatcher when pc reaches this */
```

This placement preserves `HV_MAX_CPUS=8`, `HvJitMetadata`, compact-JIT entry sizing,
and every `HvBlock`/slot metadata offset.

`iDream`'s `HvHelperInfo` is exactly:

```c
typedef struct HvHelperInfo {
    uint64_t pc;
    uint32_t insn;
    uint32_t op;
} HvHelperInfo;
```

It is 16 bytes, with `pc` at +0, `insn` at +8, and `op` at +12. The reference has
the same layout. Add only the terminal enum member:

```diff
@@
     HV_OP_CLREX,
     HV_OP_WFI,
     HV_OP_WFE,
+    HV_OP_COMPAT,      /* verified account-compatibility instruction */
 };
```

`iDream`'s `translate_one` has no special case. Add the reference's check before
normal classification:

```diff
@@
 static int translate_one(Emit *e, uint32_t insn, uint64_t pc) {
+    /* One verified CSET in EL1: the helper lets the policy replace only the
       answer observed by selected account/activation/cloud processes. */
+    if (insn == 0x1a9f07e8 && (e->flags & HV_BLOCK_EL1) && e->cpu &&
+        e->m->compat_match && e->m->compat_match(e->cpu, pc)) {
+        put_helper(e, pc, insn, HV_OP_COMPAT);
+        return 0;
+    }
     HvInsnKind kind = hv_classify(insn);
```

`put_helper` already writes the 16-byte pool record and emits `adr x6, info`,
`blr x15`, then reloads `x0`; no compact-JIT or superblock change is needed.
The helper's two pool words are unchanged: `{pc, insn, op}`. The compatibility
check is only in `translate_one`; it does not alter the instruction's guest
bytes or any translation-cache/superblock metadata. If a persistent translation
cache is later enabled, the emitter fingerprint must include this behavior;
`iDream` currently has no such cache, so this patch does not add one.

`iDream`'s `hv_helper` switch lacks `HV_OP_COMPAT`. Add:

```diff
@@
     case HV_OP_EXCEPTION: {
         return hv_exception_insn(cpu, info->insn, info->pc);
     }
+    case HV_OP_COMPAT:
+        cpu->x[8] = (cpu->nzcv & (1u << 30)) == 0;
+        if (cpu->m->compat_apply) cpu->m->compat_apply(cpu);
+        return 0;
     case HV_OP_ERET: {
```

The helper deliberately sets the original `CSET w8, ne` result first, then lets
`compat_apply` replace it only for a verified process. The return is zero so the
translated block continues at the next instruction.

In `host/vm.c`, include `legacy_vmm.h` and configure once, after CPU reset and
before the DT scan starts:

```diff
@@
 #include "dispatch.h"
 #include "dt_fixup.h"
+#include "legacy_vmm.h"
 #include "net_slirp.h"
@@
     hv_vmapple_reset_cpu(&board);
+    hv_legacy_vmm_configure(&m);
     dt_fixup_on = !c->installer &&
         hv_dt_fixup_start(board.ram, board.ram_size, VMAPPLE_MEM,
                           c->product_name, c->model_id, c->mlb);
```

The reference's `legacy_vmm.c` and `legacy_vmm_policy.c` are already exact,
verified implementations for macOS 15.6.1 (24G90), 26.6.2 (25G83), and
27.2 (`26B123`). They are explicitly being placed into `host/` manually, so
do not recreate or alter them. Their policy includes `akd`, `accountsd`,
`appleaccountd`, `amsaccountsd`, `mobileactivationd`,
`fairplaydeviceidentityd`, `apsd`, `cloudd`, `bird`, `securityd`, and `secd`.
It also preserves the real VMM answer for unrelated processes.

### Exact build changes

`Makefile`:

```diff
-HOST = $(B)/jit_region.o $(B)/enter.o $(B)/disk.o
+HOST = $(B)/jit_region.o $(B)/enter.o $(B)/disk.o \
+       $(B)/legacy_vmm.o $(B)/legacy_vmm_policy.o
```

The normal `$(ENGINE)` link therefore includes both objects for the macOS
executable and `hengevm-ref`. Add the policy test:

```diff
 TESTS = ... $(B)/test_dt_fixup $(B)/test_shutdown
+        $(B)/test_legacy_vmm
@@
 $(B)/test_dt_fixup: tests/test_dt_fixup.c host/dt_fixup.c host/dt_fixup.h | $(B)
 	$(CC) $(CFLAGS) tests/test_dt_fixup.c host/dt_fixup.c -o $@
+$(B)/test_legacy_vmm: tests/test_legacy_vmm.c host/legacy_vmm_policy.c host/legacy_vmm.h | $(B)
+	$(CC) $(CFLAGS) -Icore tests/test_legacy_vmm.c host/legacy_vmm_policy.c -o $@
```

For `libhengevm.a`:

```diff
-IOS_SRC = ... host/disk.c host/vm.c host/snapshot.c ...
+IOS_SRC = ... host/disk.c host/vm.c host/legacy_vmm.c \
+          host/legacy_vmm_policy.c host/snapshot.c ...
```

`ios/project.yml` does not enumerate engine object files; it links
`build/ios/libhengevm.a`. No source-list change is required there. The
`Makefile`'s `IOS_SRC` is the authoritative iOS engine object list.

## 2. Hardware Identity, MLB Checksum, and Device Tree (ADT/FDT) Patching

### Current identity generation

`VirtualMac.swift` generates a ten-character serial, a 17-character MLB, a
six-byte MAC, and an ECID. Its MLB is **not** valid: `generateMLB` concatenates
three prefix chars, four tail chars, four board chars, and six tail chars, but
does not solve the final base-34 checksum. It also defines an incomplete alphabet
(`...NPQRT...`) that omits `S`, so its generated values are not the 34-character
Apple alphabet. The serial and MAC are independently generated, while the C
side currently defaults to `1234` if no serial is supplied and uses a fixed
`02:48:56:4d:00:01` MAC. That makes the config, ROM, NIC, and DT capable of
disagreeing.

The reference's `devices/serial.c` derives a stable ten-character serial from
the ECID. `devices/platform.c` derives one coherent identity:

* serial: ten Apple-alphabet characters;
* MLB: first five characters follow the serial, eleven derived characters,
  and a seventeenth character solved so the weighted sum is divisible by 34;
* ROM/NIC: a registered Apple OUI plus ECID-derived bytes;
* UUID: a stable RFC-4122-shaped v4 UUID;
* model number: eleven-character `Z...` value;
* model/product/chip: one of the known profiles.

The reference's MLB check is:

```c
static size_t serial_value(char c) {
    static const char alphabet[] = "0123456789ABCDEFGHJKLMNPQRSTUVWXYZ";
    for (...) if (alphabet[i] == c) return i;
    return 0;
}

static int mlb_valid(const char *mlb) {
    size_t len = strlen(mlb), sum = 0;
    for (size_t i = 0; i < len; i++) {
        const char *p = strchr(alphabet, mlb[i]);
        if (!p) return 0;
        sum += (size_t)(((i & 1) == (len & 1)) ? 3 : 1) *
               (size_t)(p - alphabet);
    }
    return sum % 34 == 0;
}
```

The generation code solves the last character after creating the first sixteen:

```c
size_t sum = 0;
for (int i = 0; i < 16; i++)
    sum += (size_t)((i & 1) ? 3 : 1) * serial_value(out->mlb[i]);
out->mlb[16] = alphabet[(34 - sum % 34) % 34];
```

### Swift patch

Modify `ios/Henge/VirtualMac.swift` in place:

```diff
-    private static let appleChars = Array("0123456789ABCDEFGHJKLMNPQRTUVWXY")
+    private static let appleChars = Array("0123456789ABCDEFGHJKLMNPQRSTUVWXYZ")
```

Add checksum helpers immediately after `generateSerial`:

```swift
    private static func appleValue(_ character: Character) -> Int? {
        appleChars.firstIndex(of: character)
    }

    static func isValidMLB(_ value: String) -> Bool {
        let mlb = value.uppercased()
        guard mlb.count == 17,
              mlb.allSatisfy({ appleValue($0) != nil }) else { return false }
        var sum = 0
        for (index, character) in mlb.enumerated() {
            guard let value = appleValue(character) else { return false }
            sum += ((index & 1) == (mlb.count & 1) ? 3 : 1) * value
        }
        return sum % 34 == 0
    }

    private static func mlbCheckCharacter(_ prefix: String) -> Character {
        var sum = 0
        for (index, character) in prefix.enumerated() {
            sum += (index & 1 == 1 ? 3 : 1) * (appleValue(character) ?? 0)
        }
        return appleChars[(34 - sum % 34) % 34]
    }
```

Replace `generateMLB` with a 17-character value that preserves the user-facing
board tag and model preset:

```diff
     static func generateMLB(boardID: String = defaultBoardID) -> String {
         let prefix = serialPrefixes.randomElement() ?? "C02"
-        let cleanBoard = boardID.uppercased().filter { appleChars.contains($0) }
-        let boardTag = String((cleanBoard + "J813").prefix(4))
-        var tail = ""
-        for _ in 0..<10 {
-            tail.append(appleChars.randomElement() ?? "M")
-        }
-        return prefix + String(tail.prefix(4)) + boardTag + String(tail.suffix(6))
    }
```

The exact implementation is:

```swift
    static func generateMLB(boardID: String = defaultBoardID) -> String {
        let prefix = serialPrefixes.randomElement() ?? "C02"
        let cleanBoard = boardID.uppercased().filter { appleValue($0) != nil }
        let boardTag = String((cleanBoard + "J813").prefix(4))
        var value = prefix + String((0..<2).map { _ in appleChars.randomElement()! })
        value += boardTag
        for _ in 0..<8 {
            value.append(appleChars.randomElement() ?? "M")
        }
        precondition(value.count == 16)
        return value + String(mlbCheckCharacter(value))
    }
```

This keeps the first five characters tied to the serial prefix and the board
tag, while the final character is the required checksum. The UI fields remain
editable; no field is removed or renamed.

Change runtime resolution so an explicit, valid custom MLB remains authoritative,
while an invalid or empty value is replaced by a valid generated value:

```diff
     var resolvedMLB: String {
-        let trimmed = hardwareMLB?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
-        return trimmed.isEmpty ? MacHardwareIdentity.generateMLB(boardID: resolvedBoardID) : String(trimmed.prefix(24))
+        let trimmed = hardwareMLB?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
+        return MacHardwareIdentity.isValidMLB(trimmed)
            ? trimmed
            : MacHardwareIdentity.generateMLB(boardID: resolvedBoardID)
    }
```

For persistence, `ensureHardwareIdentity` should call `resolvedMLB` rather than
accepting any nonempty string:

```diff
-        if hardwareMLB?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
-            hardwareMLB = MacHardwareIdentity.generateMLB(boardID: resolvedBoardID)
-            changed = true
-        }
+        if !MacHardwareIdentity.isValidMLB(hardwareMLB ?? "") {
+            hardwareMLB = MacHardwareIdentity.generateMLB(boardID: resolvedBoardID)
+            changed = true
+        }
```

The same valid check is used by `regenerateHardwareIdentity`. Keep the existing
`Mac17,3`, `Mac17,4`, `Mac17,5`, `J813AP`, `J815AP`, and `J714AP` presets.

### C identity source

Add exact reference files:

* `devices/serial.h` (SHA-256 `b800a733...1c2a2`);
* `devices/serial.c` (SHA-256 `6093a743...a72943`);
* `devices/platform.h` (SHA-256 `3bf789c6...095ac242`);
* `devices/platform.c` (SHA-256 `2a7b0851...4469f56`).

The exact operation is:

```sh
cp /workspaces/blkdev9/devices/serial.h devices/serial.h
cp /workspaces/blkdev9/devices/serial.c devices/serial.c
cp /workspaces/blkdev9/devices/platform.h devices/platform.h
cp /workspaces/blkdev9/devices/platform.c devices/platform.c
```

Before using them, extend `chosen_profiles` to preserve iDream's M5 presets:

```diff
 static const MacProfile chosen_profiles[] = {
+    {"Mac17,3", "MacBook Air 13-inch (M5)", "Apple M5"},
+    {"Mac17,4", "MacBook Air 15-inch (M5)", "Apple M5"},
+    {"Mac17,5", "MacBook Pro 14-inch (M5)", "Apple M5"},
     {"Mac17,13", "MacBook Pro 14-inch", "Apple M5 Pro"},
 };
```

Add an exported MLB validator to `platform.h/c` so C callers can preserve a
valid user MLB instead of silently replacing it:

```c
int hv_platform_mlb_valid(const char *mlb);
```

Implementation is the `mlb_valid` logic above, made non-static. In `host/vm.c`,
after `hv_platform_from_ecid`, preserve a valid explicit MLB:

```c
if (c->mlb && hv_platform_mlb_valid(c->mlb))
    snprintf(id.mlb, sizeof id.mlb, "%s", c->mlb);
```

The config region must still receive the same serial and model:

```diff
 HvCfgParams cfg = {.nr_cpus = (uint32_t)ncpus, .ecid = c->ecid, .seed = c->seed,
-                   .serial = c->serial, .model = c->model, .soc_name = c->soc_name, .mlb = c->mlb};
+                   .serial = id.serial, .model = id.model, .soc_name = id.soc_name};
```

The MAC is chosen once and used for NIC, config, and ROM:

```c
uint8_t mac[6];
if (c->has_mac_en0) memcpy(mac, c->mac_en0, 6);
else hv_platform_mac_from_ecid(c->ecid, mac);
HvPlatformId id;
hv_platform_from_ecid(&id, c->ecid, mac, c->serial);
```

This preserves the editable MAC field and keeps all identity surfaces
consistent. Do not add a guessed `board_id` offset to `VMAppleCfg`; the
reference's layout has no such field. The board ID is represented by the
model/profile and the MLB's first five characters, and is validated by the
model-specific MLB check.

Modify `devices/cfg.c`:

```diff
 #include <stdlib.h>
 #include <string.h>

+#include "serial.h"

@@
-    put_str(c->serial, p->serial ? p->serial : "1234");
     put_str(c->unk8, "D/A");
     put_str(c->model, p->model ? p->model : "VM0001");
-    if (p->mlb && *p->mlb) put_str(c->mlb, p->mlb);
     c->unk10 = 1;
```

And replace the serial assignment with:

```c
if (p->serial && *p->serial) put_str(c->serial, p->serial);
else hv_serial_from_ecid(c->serial, p->ecid);
```

The `mlb` member at `0x560` is intentionally left in `iDream`'s layout because
the firmware already consumes it. The reference removed it as an unknown slot,
but iDream's direct runtime path uses it and the requested compatibility
requires it. Keep the offset assertion and populate it from `id.mlb` in
`HvCfgParams`; therefore keep `mlb` in `HvCfgParams` and add it to the
initializer. Do not change `board_id`, `model`, or `soc_name` offsets.

Modify `ios/Henge/Native/henge-vm.c` only to retain the existing
`henge_vm_set_hardware_identity` API and pass `identity_mlb` as before;
`host/vm.c` now validates it and derives the rest. Its `cfg_model` currently
prefers `identity_board` (Board ID) over `identity_model`; replace that with
the actual model ID:

```diff
-    const char *cfg_model = identity_board[0] ? identity_board : (identity_model[0] ? identity_model : NULL);
     HvVmConfig c = {.rom = rom, .disk = disk, .aux = aux, .ecid = ecid, .seed = seed,
                     .ram_mb = ram_mb, .ncpus = cpus, .log = 1,
                     .serial = identity_serial[0] ? identity_serial : NULL,
-                    .model = cfg_model,
                    .soc_name = identity_soc[0] ? identity_soc : NULL,
                    .product_name = identity_name[0] ? identity_name : NULL,
                    .model_id = identity_model[0] ? identity_model : NULL,
                    .mlb = identity_mlb[0] ? identity_mlb : NULL,
                    .has_mac_en0 = identity_has_mac,
                    .jit_rx = jit->rx_addr, .jit_rw = jit->rw_addr, .jit_bytes = jit->size};
```

and set `.model = identity_model[0] ? identity_model : NULL`.

### DT patch

Replace `host/dt_fixup.h` exactly with the reference version (SHA-256
`28e1d5e3...a0d1ceae`). It adds `HvPlatformId`, `hv_dt_fixup_set_identity`,
and documents the exact identity properties. Replace `host/dt_fixup.c`
exactly with the reference version (SHA-256 `2d70c27b...41c7b1`). The exact
operation is:

```sh
cp /workspaces/blkdev9/host/dt_fixup.h host/dt_fixup.h
cp /workspaces/blkdev9/host/dt_fixup.c host/dt_fixup.c
```

The reason the observed log failed is now explicit:

* `iDream` accepts only FDT blobs with `0xd00dfeed`; the macOS 27.2 tree is
  Apple's magic-less ADT (`{nprop,nchild,...}`).
* `iDream` scans only 4 KiB-aligned magic, so it cannot find an ADT at a
  16-byte heap alignment.
* `find_by_string` walks back only to FDT magic and, when none exists, patches
  the product-name string directly. It therefore rewrites only four strings:
  product-name, nearby MLB, model, and possibly a second name occurrence.
* It never walks ADT nodes, never anchors on `serial-number`, and never patches
  `serial-number`, `model-number`, `system-id`, `ROM`, or `compatible`.

The reference fixes this by:

* `adt_walk` with `apply=0` validation and `apply=1` mutation;
* `identity_prop` for `serial-number`, `mlb-serial-number`, `model-number`,
  and `system-id`;
* `target-type` plus `model` and `product-name`;
* `find_boot_args_tree` using the exact `DeviceTreeP` address/length;
* `find_by_property` anchored on `serial-number`;
* `patch_adt_containing`/`patch_adt_containing_prop`, which verify `/product`
  and `/arm-io` before rewriting the full identity;
* 16-byte FDT scans in `scan_pass`;
* `replace_identity` that can grow a short property only inside the
  boot_args-published buffer.

The reference also fixes teardown races: `scan_busy` is set before thread
creation, `wait_thread_done` waits for a pass, `hv_dt_fixup_stop` clears
`active` and waits, and `hv_dt_fixup_start` waits before repointing `ram`.
In `host/vm.c`, stop the DT thread before `hv_vmapple_destroy` frees RAM:

```diff
     stop_pointer();
     hv_net_detach();
     net_on = 0;
     hv_audio_detach();
     hv_vmapple_destroy(&board);
```

Add:

```c
if (dt_fixup_on) {
    hv_dt_fixup_stop();
    dt_fixup_on = 0;
}
```

before `hv_vmapple_destroy`. `board_poll` already stops after the first GPU
frame, but restart teardown must not rely on that callback.

### Build and tests

Add `devices/serial.o` and `devices/platform.o` to `DEV`:

```diff
-DEV = ... $(B)/cfg.o $(B)/bdif.o ...
+DEV = ... $(B)/cfg.o $(B)/serial.o $(B)/platform.o $(B)/bdif.o ...
```

Add exact reference tests:

```sh
cp /workspaces/blkdev9/tests/test_serial.c tests/test_serial.c
cp /workspaces/blkdev9/tests/test_platform.c tests/test_platform.c
cp /workspaces/blkdev9/tests/test_legacy_vmm.c tests/test_legacy_vmm.c
cp /workspaces/blkdev9/tests/test_dt_fixup.c tests/test_dt_fixup.c
```

The test DT file is the exact reference version (SHA-256
`c0a22eae...e35f17a6`) and covers magic-less ADT, identity properties,
short-slot growth, and 4-byte-aligned FDT discovery. Add the corresponding
Makefile targets from the reference:

```make
$(B)/test_dt_fixup: tests/test_dt_fixup.c host/dt_fixup.c host/dt_fixup.h \
                    devices/platform.c devices/platform.h devices/serial.c devices/serial.h | $(B)
	$(CC) $(CFLAGS) tests/test_dt_fixup.c host/dt_fixup.c devices/platform.c devices/serial.c -o $@
$(B)/test_serial: tests/test_serial.c devices/serial.c devices/serial.h | $(B)
	$(CC) $(CFLAGS) tests/test_serial.c devices/serial.c -o $@
$(B)/test_platform: tests/test_platform.c devices/platform.c devices/platform.h \
                    devices/serial.c devices/serial.h | $(B)
	$(CC) $(CFLAGS) tests/test_platform.c devices/platform.c devices/serial.c -o $@
```

`IOS_SRC`'s wildcard already includes `devices/*.c`, so the new platform and
serial sources enter `libhengevm.a` automatically. `ios/project.yml` needs no
change.

## 3. Additional iCloud / Activation Dependencies Check

### AES/FairPlay

`iDream` and `_blkdev9` have identical `aes2` behavior: `aes1` implements the
FIFO crypto path, while `aes2` is a logged read-zero/write-stub MMIO. That is
not a blocker for `akd`, `mobileactivationd`, or FairPlay in the compared
versions; those processes rely primarily on the validated identity and the
guest's normal system services. Do not invent AES2 crypto semantics in this
patch. The reference's `vmapple.c` adds macOS 27 AVP CTRR/sealed-register
stubs; iDream already has the same MMIO definitions and behavior. No change
is required for AES or `vmapple.c`.

### DNS, TCP/TLS, and RTC

`host/dns_proxy.c` is function-for-function identical in both trees:
`DNSServiceQueryRecord` supplies system resolver answers, unsupported/local
queries fall back to libslirp, and lifecycle waits drain inflight lookups.
`host/net_slirp.c` has the same slirp configuration and TCP/TLS forwarding
path. No Apple-specific TLS interception or certificate bypass is present in
either tree, which is correct: APNs/Apple endpoints should use the guest's
normal TLS stack. No change is required.

`devices/pl031.c` is identical and returns host `time(NULL)` plus its offset.
`devices/vmapple.c` also has the same RTC-select MMIO and Unix-time counter,
and the same wall-clock values. This is sufficient for certificate/token
validity checks; a clock skew remains a host/guest issue, not a code mismatch.
Do not add a fake clock or alter certificate validation.

### MoreRam / Anisette

`ios/Henge/MoreRam/MoreRamManager.swift` is host-side Anisette provisioning:
it stores Apple ID credentials/ADI data in the Keychain and obtains headers
from the configured server. It does not inspect or modify `HvMachine`,
`legacy_vmm`, guest memory, or the DT. The reference has no corresponding
implementation, and there is no conflict. Keep the existing flow unchanged.
The only required integration is that the guest's selected Apple service
processes receive the software identity through `legacy_vmm`; host-side
Anisette remains independent.

## 4. Exact Surgical Patch Blueprint for `iDream`

### File operation list

Apply in this order:

1. Add `host/legacy_vmm.h`, `host/legacy_vmm.c`, and
   `host/legacy_vmm_policy.c` exactly as provided manually.
2. Add `devices/serial.h`, `devices/serial.c`, `devices/platform.h`, and
   `devices/platform.c` from the reference, then apply the M5 profile and
   MLB-validator additions above.
3. Replace `host/dt_fixup.h` and `host/dt_fixup.c` from the reference.
4. Modify `core/machine.h`, `core/translate.h`, `core/translate.c`,
   `core/dispatch.c`, `host/vm.c`, `devices/cfg.c`, and
   `ios/Henge/Native/henge-vm.c`.
5. Modify `ios/Henge/VirtualMac.swift`.
6. Modify `Makefile`; do not modify `ios/project.yml`.
7. Add/replace the four focused tests.

### `core/machine.h`

```diff
@@
     uint64_t (*icc_read)(struct HvMachine *m, HvCpu *cpu, uint32_t reg);
     void (*icc_write)(struct HvMachine *m, HvCpu *cpu, uint32_t reg, uint64_t v);

+    int (*compat_match)(HvCpu *cpu, uint64_t pc);
+    void (*compat_apply)(HvCpu *cpu);
+    uint64_t compat_pc;
+    uint32_t compat_proc_comm;

     uint64_t stop_pc;
```

### `core/translate.h`

```diff
@@
     HV_OP_WFI,
     HV_OP_WFE,
+    HV_OP_COMPAT,
 };
```

### `core/translate.c`

```diff
@@
 static int translate_one(Emit *e, uint32_t insn, uint64_t pc) {
+    if (insn == 0x1a9f07e8 && (e->flags & HV_BLOCK_EL1) && e->cpu &&
+        e->m->compat_match && e->m->compat_match(e->cpu, pc)) {
+        put_helper(e, pc, insn, HV_OP_COMPAT);
+        return 0;
+    }
     HvInsnKind kind = hv_classify(insn);
```

### `core/dispatch.c`

```diff
@@
     case HV_OP_EXCEPTION: {
         return hv_exception_insn(cpu, info->insn, info->pc);
     }
+    case HV_OP_COMPAT:
        cpu->x[8] = (cpu->nzcv & (1u << 30)) == 0;
        if (cpu->m->compat_apply) cpu->m->compat_apply(cpu);
        return 0;
     case HV_OP_ERET: {
```

### `host/vm.c`

```diff
@@
 #include "dispatch.h"
 #include "dt_fixup.h"
+#include "legacy_vmm.h"
+#include "platform.h"
@@
-    uint8_t mac[6] = {0x02, 0x48, 0x56, 0x4d, 0x00, 0x01};
-    if (c->has_mac_en0) memcpy(mac, c->mac_en0, 6);
-    HvCfgParams cfg = {.nr_cpus = (uint32_t)ncpus, .ecid = c->ecid, .seed = c->seed,
-                       .serial = c->serial, .model = c->model, .soc_name = c->soc_name, .mlb = c->mlb};
+    uint8_t mac[6];
+    if (c->has_mac_en0) memcpy(mac, c->mac_en0, 6);
+    else hv_platform_mac_from_ecid(c->ecid, mac);
+    HvPlatformId id;
+    hv_platform_from_ecid(&id, c->ecid, mac, c->serial);
+    if (c->model && *c->model) hv_platform_model(&id, c->model);
+    if (c->product_name && *c->product_name)
+        snprintf(id.product_name, sizeof id.product_name, "%s", c->product_name);
+    if (c->soc_name && *c->soc_name)
+        snprintf(id.soc_name, sizeof id.soc_name, "%s", c->soc_name);
+    if (c->mlb && hv_platform_mlb_valid(c->mlb))
+        snprintf(id.mlb, sizeof id.mlb, "%s", c->mlb);
+    HvCfgParams cfg = {.nr_cpus = (uint32_t)ncpus, .ecid = c->ecid, .seed = c->seed,
+                       .serial = id.serial, .model = id.model, .soc_name = id.soc_name,
+                       .mlb = id.mlb};
@@
     hv_vmapple_reset_cpu(&board);
+    hv_legacy_vmm_configure(&m);
+    hv_dt_fixup_set_identity(c->installer ? NULL : &id);
     dt_fixup_on = !c->installer &&
         hv_dt_fixup_start(board.ram, board.ram_size, VMAPPLE_MEM,
-                          c->product_name, c->model_id, c->mlb);
+                          c->product_name && *c->product_name ? c->product_name : id.product_name,
+                          c->model_id && *c->model_id ? c->model_id : id.model);
@@
     hv_net_detach();
     net_on = 0;
     hv_audio_detach();
+    if (dt_fixup_on) {
        hv_dt_fixup_stop();
        dt_fixup_on = 0;
    }
    hv_vmapple_destroy(&board);
```

The `cfg.mac_en1`, `mac_wifi0`, and `mac_bt0` values remain derived from the
same primary MAC, with distinct low bytes. The ROM is `id.rom`, which is the
same primary MAC.

### `devices/cfg.c`

```diff
@@
 #include <stdlib.h>
 #include <string.h>

+#include "serial.h"

@@
-    put_str(c->serial, p->serial ? p->serial : "1234");
+    if (p->serial && *p->serial) put_str(c->serial, p->serial);
+    else hv_serial_from_ecid(c->serial, p->ecid);
```

Keep `c->mlb` and `HvCfgParams.mlb`.

### `ios/Henge/Native/henge-vm.c`

```diff
-    const char *cfg_model = identity_board[0] ? identity_board : (identity_model[0] ? identity_model : NULL);
     HvVmConfig c = {.rom = rom, .disk = disk, .aux = aux, .ecid = ecid, .seed = seed,
                     .ram_mb = ram_mb, .ncpus = cpus, .log = 1,
                     .serial = identity_serial[0] ? identity_serial : NULL,
-                    .model = cfg_model,
+                    .model = identity_model[0] ? identity_model : NULL,
```

### `Makefile`

```diff
-HOST = $(B)/jit_region.o $(B)/enter.o $(B)/disk.o
+HOST = $(B)/jit_region.o $(B)/enter.o $(B)/disk.o \
+       $(B)/legacy_vmm.o $(B)/legacy_vmm_policy.o
-DEV = ... $(B)/cfg.o $(B)/bdif.o ...
+DEV = ... $(B)/cfg.o $(B)/serial.o $(B)/platform.o $(B)/bdif.o ...
@@
-IOS_SRC = ... host/disk.c host/vm.c host/snapshot.c ...
+IOS_SRC = ... host/disk.c host/vm.c host/legacy_vmm.c \
+          host/legacy_vmm_policy.c host/snapshot.c ...
```

Add the test targets and test names shown in section 2. No `ios/project.yml`
change is needed.

### Verification gates

1. `make test_serial test_platform test_legacy_vmm test_dt_fixup`
   must pass.
2. `make ios-lib` must contain `legacy_vmm.o`, `legacy_vmm_policy.o`,
   `platform.o`, `serial.o`, and `dt_fixup.o`.
3. For a generated MLB, validate 17 chars, Apple alphabet, and weighted sum
   modulo 34.
4. Boot macOS 15.6.1, 26.6.2, and 27.2 (`26B123`) and verify:
   * `akd`, `accountsd`, `appleaccountd`, `amsaccountsd`, `apsd`,
     `cloudd`, `bird`, `securityd`, `secd`, `mobileactivationd`, and
     `fairplaydeviceidentityd` use the software identity;
   * unrelated processes retain the real VMM answer;
   * serial, MLB, model, product name, ROM, MAC, UUID, and model number
     agree across config, DT, NIC, and System Information;
   * no `no tree magic` fallback is required for the macOS 27.2 ADT;
   * Apple ID/iCloud, App Store, iMessage, FaceTime, and activation complete
     without certificate, token, or identity mismatch errors.
