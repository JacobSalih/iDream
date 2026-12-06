# iDream Phone Storage Feasibility

Date: 2026-11-25

Status: Manual Android tools and Mac image preparation implemented;
device-specific validation is still required.

This is not an implemented network-disk feature or a verified phone setup.
The new tools do not unlock bootloaders, flash kernels, format live phone
partitions, or change iDream's application code. Existing unrelated worktree
changes are preserved.

The identified candidates are an iPhone 7 running jailbroken iOS 15 and a
Samsung Galaxy Note10. The Note10's exact SM-N970 variant, installed kernel,
root status and available storage have not yet been read from the device.

## Delivered Tools

- `tools/phone_ssd/create_apfs_image.py`: creates only a new raw `.img`,
  with GPT and one APFS data partition, using macOS tools. It refuses
  existing files and verifies the newly created file's ownership and its
  whole virtual-disk mapping before partitioning.
- `tools/phone_ssd/android/module/`: a Magisk App tools module containing
  `idream-phone-ssd`. Installation does not change USB or run the helper at
  boot. `probe` is read-only; manual `start` requires a separate image and
  explicit sole-writer acknowledgement. A busy controller requires an
  additional explicit `--takeover`.
- `tools/phone_ssd/iphone/probe.sh`: read-only iPhone 7 / iOS 15 diagnostics.
  This is not an iOS USB mass-storage driver.
- `tools/phone_ssd/README.md`: provisioning order, validation evidence and
  the remaining physical-device checks.

The Android helper preserves FUA, reads restoration state as data rather
than shell code, and does not displace a third party during recovery. It
rejects raw block devices, linked files, sparse backing files, unsupported
containers and inconsistent GPT/APFS geometry. Its bounded header checks
are not a full filesystem or GPT CRC verification.

The Mac file can be sparse; transfer it with full allocation into the
Android's private, root-owned image directory. The phone's advertised
capacity is not the available image capacity.

## Requirements

- Keep the large VM disk images on another device, rather than downloading a
  complete copy to the 64 GB iPad.
- Preserve the phone's operating system, applications, and existing data.
- Use actual available storage, not the phone's advertised 128/256 GB capacity.
- Keep the iDream application, CPU execution, guest RAM, and JIT on the iPad.
  Sharing storage does not provide the phone's RAM or processor to the VM.
- Support offset-based reads and writes, ordering, and durable flushes.
- Never acknowledge successful durable writes while disconnected.
- Allow only one writer to each exported VM disk.

## Options

| Device / transport | Feasibility | Existing iDream support |
| --- | --- | --- |
| Normal iPhone, direct USB APFS disk | Apple File Sharing is document copying, not an export of the internal APFS disk | Not a supported phone-as-disk path |
| Normal iPhone, custom network server app | Possible experiment while the server remains active; background execution is not an always-on guarantee | Requires a new remote backend and server |
| iPhone 7 / jailbroken iOS 15, direct Lightning cable | No working iOS USB mass-storage driver has been established; jailbreak alone is insufficient | Diagnostic probe only, not a disk driver |
| Jailbroken iPhone, network daemon | Worth evaluating; daemon installation and availability depend on the jailbreak and OS | Requires a new remote backend and a suitable server |
| Root Galaxy Note10, USB mass-storage gadget | Manual prototype implemented; root alone is insufficient and the exact kernel is still unknown | Could reuse the external-file backend if iPadOS mounts it successfully |
| Android, userspace network server | Does not inherently require root or an APFS driver; sleep and power management still matter | Requires a new remote backend and server |

## ADR-PHONE-001: Prefer a Real USB Disk When Supported

### Status

Prototype implemented; pending the exact Note10 variant, kernel capabilities
and hardware test.

### Context

iDream currently opens local or mounted external files with POSIX
`open`/`fstat` and performs `pread`/`pwrite`. It does not accept SMB, SFTP,
WebDAV, or NBD URLs as disk backends. Seeing a remote folder in Files does not
prove that iDream can read and write its VM image without local materialization.

Apple's File Provider APIs ordinarily provide/download local file contents.
The public `NSFileProviderPartialContentFetching` protocol is documented for
macOS, not iPadOS; it cannot be assumed to solve iPad VM streaming.

### Decision

First check whether the Android has a working USB device controller and
mass-storage gadget support. If it does, test a separate, disposable image:

```text
Android ext4/f2fs storage
  -> independent raw whole-disk image
     -> GPT + one APFS data partition
        -> portable iDream VM directory and images
  -> USB mass-storage gadget
  -> iPadOS external volume
  -> existing iDream external-file backend
