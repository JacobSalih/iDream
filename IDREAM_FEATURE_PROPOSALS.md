# iDream Future Feature Proposals

The following are design proposals and have not yet been implemented. All RAM settings continue the current policy: allocating up to 100% of physical RAM—or exceeding physical RAM—is permitted; warnings are shown without automatic reservation, downscaling, or blocking.

## 1. Performance Profiles

### Storage & Application

- Save both global defaults and per-virtual-Mac overrides.
- Each profile includes name, refresh rate, CPU scheduling, idle wake behavior, disk write mode, JIT cache and metadata mode, display routing, and resolution.
- RAM can be set to "Keep current allocation" or an explicit value; applying a profile must never silently adjust RAM.
- Setting changes are categorized into three states: "Apply immediately", "Next Mac boot", and "Restart iDream".
- JIT cache size is fixed for the current iDream launch session, so cache size changes must not be disguised as immediate.

### Development

- 60 Hz, performance-core priority, retaining sufficient JIT cache capacity.
- Separate options for fast writes vs. fuller sync modes, preserving the reliability trade-off.
- Save shared folders, virtual Mac working directories, and common terminal workspaces.
- Enable short-lived statistics for compilation, CPU, translation, and disk latency without long-term high-frequency log collection.
- Switching projects only switches the workspace without reconfiguring RAM or rebuilding the VM.

### Low Power

- 30 Hz, lower scheduling priority, disable active idle polling.
- Preserve user-specified RAM without automatically reducing memory for power savings.
- Charging state, Low Power Mode, and thermal state can trigger profile suggestions, without switching automatically by default.
- Comparisons display elapsed time and power consumption trends for the same workload rather than a single incomparable percentage.

### External Display

- Use the external display as the primary screen while keeping trackpad, keyboard, and controls on the iPad.
- Save resolution, refresh rate, scaling, and cursor settings per display identifier.
- Do not automatically increase the refresh rate of all virtual Macs just because a 120 Hz display is connected.
- Switch back to the iPad when unplugging the display, keeping the live session running without rebooting.
- When an SSD and display share a hub, warn about observable connection and I/O issues without treating guesses as confirmed hub hardware diagnostics.

### Acceptance Criteria

- Applied profile results match user-selected values, and RAM warnings never become hard limits.
- Settings awaiting a Mac boot or an iDream restart display a clear pending state.
- External display hot-plugging, Low Power Mode changes, and language switching never rebuild the VM.

## 2. SSD Boot Preflight

### One Entry Point, Three Outcomes

- Pass: Ready to boot.
- Warning: User can confirm to proceed (e.g., high RAM allocation or low remaining disk space).
- Block: Missing required files, mismatched target identity, inaccessible permissions, or corrupted/incompatible snapshots where safe boot is proven impossible.

### Preflight Checks

1. Verify that the security-scoped bookmark is valid, the SSD is readable/writable, and the folder still matches the user-selected target.
2. Match the virtual Mac's UUID and storage target identity rather than relying solely on volume name or path.
3. Check the manifest, virtual disk, firmware, and required machine data.
4. Estimate space needed for snapshots, installation temp files, and sparse disk expansion based on actual free space on the SSD; distinguish logical size from allocated size.
5. Check current JIT status and whether the prewarmed cache meets launch requirements. Preflight must not execute an unprotected trap to probe JIT or assume an attached debugger guarantees working JIT.
6. Verify snapshot format version, machine identity, virtual hardware, and required memory configuration rather than judging compatibility by file extension alone.
7. JIT metadata storage format is not part of the guest snapshot state and must not mark snapshots incompatible when toggled.
8. Display RAM, app memory limit, and current memory pressure without deducting a safety budget or blocking full allocation.

### Remediation Actions

- Re-select the SSD, supply missing files, re-enable JIT, or choose a cold boot.
- Preserve original files when a snapshot has issues, letting the user choose a cold boot or export diagnostics.
- When low on space, list only iDream-owned temp files and snapshots without scanning or deleting other user data.
- Re-verify target identity before any deletion; require re-confirmation if the target state changed since the confirmation prompt.

### Preflight Report

- Show the issue, check timestamp, specific path, current value, and required value.
- Export a shareable diagnostic summary with account info, tokens, and private directory details stripped by default.
- Cache successful preflight results, but force a re-check if the SSD remounts, the manifest changes, or permissions expire.

## 3. Other Priority Directions

### Performance Recording & Bottleneck Diagnosis

- User-initiated 30 to 60 second recording aligning CPU, JIT recompilation, disk latency, GPU frame times, and thermal state.
- Compare results for the same VM and workload across two profiles.
- Distinguish "recompilation due to insufficient cache capacity", "CPU-bound", and "SSD I/O wait" instead of generically blaming low memory.

### SSD Disconnect Guard

- Stop issuing new I/O upon detecting a disconnect, preserve confirmed state, and wait for user intervention.
- Only allow an SSD with the original storage identity to reconnect; never resume writes to a different SSD even if it shares the same name.
- Do not automatically promise lossless resume before verifying virtual disk and guest consistency.

### Configuration Change Tracking

- Keep a small history of configuration versions and diffs per Mac.
- Reverting configuration does not revert disk contents; keep the two actions separate.
- Record configuration prior to a failure to help correlate RAM, JIT, refresh rate, or disk mode issues.

### Disk Space Estimation

- Display snapshots, installation temp files, and current virtual disk allocated size.
- Estimate space required for the next snapshot and installation step without treating a sparse disk's maximum capacity as used space.
- Cleanup preview lists only iDream-owned items, shows reclaimable space, and requires explicit confirmation.

### Implementation Order

1. SSD Boot Preflight: Directly reduces boot failures, wrong-drive disconnects, and out-of-space errors.
2. Performance Profiles & Config Diffs: Makes existing tuning easier to reuse consistently.
3. Performance Recording: Uses real measurements to guide the next round of optimizations.
4. SSD Disconnect Guard: Requires more physical device and fault-injection testing before adding automatic recovery.
