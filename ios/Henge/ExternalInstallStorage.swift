import Darwin
import Foundation

/// The three ways Henge can use storage when installing and running macOS:
/// 1. `internalOnly`: Stock behavior — installer files and the virtual Mac both stay on this iPad.
/// 2. `externalStaging`: Installer downloads (.ipsw) and temporary restore cache use the external USB-C drive
///    and are automatically cleaned up after install; the installed Mac lives on this iPad and runs without the drive.
/// 3. `externalFull`: Installer files AND the entire virtual Mac (disk.img, NVRAM, ROM) live on the external USB-C
///    drive, taking almost zero internal iPad space; requires the drive plugged in whenever running that Mac.
enum InstallStorageMode: String, CaseIterable, Identifiable, Codable {
    case internalOnly
    case externalStaging
    case externalFull

    var id: String { rawValue }

    var title: String {
        switch self {
        case .internalOnly:
            return L10n.text("Internal Storage (Default)")
        case .externalStaging:
            return L10n.text("External Install → Save Locally")
        case .externalFull:
            return L10n.text("Full External SSD (Portable)")
        }
    }

    var shortTitle: String {
        switch self {
        case .internalOnly:
            return L10n.format("This %@", Device.name)
        case .externalStaging:
            return L10n.format("External Install → %@", Device.name)
        case .externalFull:
            return L10n.text("Full External SSD")
        }
    }

    var subtitle: String {
        switch self {
        case .internalOnly:
            return L10n.format("Default mode: Download and install macOS directly on this %@'s internal storage.", Device.name)
        case .externalStaging:
            return L10n.format("Ideal for 64 GB %@: Stores 12–24 GB installer and temporary files on the external drive and cleans them up automatically after installation, leaving the finished Mac on your %@ so you can unplug the drive.", Device.name, Device.name)
        case .externalFull:
            return L10n.format("Keeps installer files and the entire virtual Mac (64 GB disk.img) on the external SSD, using almost zero internal %@ space and letting you boot directly on another iPad.", Device.name)
        }
    }

    var needsExternalDrive: Bool {
        self != .internalOnly
    }
}

/// Thread-safe registry of resolved security-scoped external drive folders for individual VirtualMacs
/// and `ExternalInstallStorage`. Centralizing security-scoped URL retention by canonical path prevents
/// one subsystem (or one VM) from revoking the process-wide iOS sandbox extension while another VM or
/// the installer is still accessing the same external USB drive.
final class ExternalDriveRegistry: @unchecked Sendable {
    static let shared = ExternalDriveRegistry()

    private let lock = NSLock()
    private var folders: [UUID: URL] = [:]
    private var relativePaths: [UUID: String] = [:]
    private var driveTargets: [UUID: ExternalDriveTarget] = [:]
    private var activeScopesByPath: [String: URL] = [:]

    private init() {}

    nonisolated static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    nonisolated static func isSameVolumeOrPath(_ a: URL, _ b: URL) -> Bool {
        let pa = canonicalPath(a)
        let pb = canonicalPath(b)
        if pa == pb || pa.hasPrefix(pb + "/") || pb.hasPrefix(pa + "/") {
            return true
        }
        if let va = (try? a.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString,
           let vb = (try? b.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString,
           !va.isEmpty && va == vb {
            return true
        }
        if let volA = (try? a.resourceValues(forKeys: [.volumeURLKey]))?.volume,
           let volB = (try? b.resourceValues(forKeys: [.volumeURLKey]))?.volume,
           canonicalPath(volA) == canonicalPath(volB) {
            return true
        }
        var sa = statfs()
        var sb = statfs()
        if statfs(a.path, &sa) == 0 && statfs(b.path, &sb) == 0 {
            let mntA = withUnsafeBytes(of: sa.f_mntonname) {
                String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
            }
            let mntB = withUnsafeBytes(of: sb.f_mntonname) {
                String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
            }
            if !mntA.isEmpty && mntA != "/" && mntA == mntB {
                return true
            }
        }
        return false
    }

    /// Ensures security-scoped access is active for `url` without revoking existing access on the same path.
    @discardableResult
    func retainScope(for url: URL) -> Bool {
        let key = Self.canonicalPath(url)
        lock.lock()
        if activeScopesByPath[key] != nil {
            lock.unlock()
            return true
        }
        lock.unlock()

        let granted = url.startAccessingSecurityScopedResource()
        if granted {
            lock.lock()
            if activeScopesByPath[key] == nil {
                activeScopesByPath[key] = url
                lock.unlock()
            } else {
                lock.unlock()
                url.stopAccessingSecurityScopedResource()
            }
        }
        return granted
    }

    /// Releases a cached security scope only when its path is no longer mounted/reachable.
    func releaseScopeIfUnmounted(for url: URL) {
        let key = Self.canonicalPath(url)
        var isDir: ObjCBool = false
        let mounted = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            && isDir.boolValue
            && FileManager.default.isWritableFile(atPath: url.path)
        guard !mounted else { return }
        lock.lock()
        let old = activeScopesByPath.removeValue(forKey: key)
        lock.unlock()
        old?.stopAccessingSecurityScopedResource()
    }

    /// Releases a cached security scope if no remaining Mac (nor `keepURL`) uses the same canonical path.
    func releaseScopeIfUnused(for url: URL, keepURL: URL? = nil) {
        let key = Self.canonicalPath(url)
        let keepKey = keepURL.map { Self.canonicalPath($0) }
        lock.lock()
        let stillUsedByFolder = folders.values.contains { Self.canonicalPath($0) == key }
        let stillUsedByKeep = (keepKey == key)
        let old = (!stillUsedByFolder && !stillUsedByKeep) ? activeScopesByPath.removeValue(forKey: key) : nil
        lock.unlock()
        old?.stopAccessingSecurityScopedResource()
    }

    /// Releases all security scopes belonging to the ejected/removed drive volume or path.
    func forceReleaseAllScopes(matching driveURL: URL) {
        lock.lock()
        var toStop: [URL] = []
        for (key, url) in activeScopesByPath where Self.isSameVolumeOrPath(url, driveURL) {
            toStop.append(url)
            activeScopesByPath.removeValue(forKey: key)
        }
        lock.unlock()
        for url in toStop {
            url.stopAccessingSecurityScopedResource()
        }
    }

    /// Releases every active security scope held by Henge.
    func forceReleaseAllScopes() {
        lock.lock()
        let toStop = Array(activeScopesByPath.values)
        activeScopesByPath.removeAll()
        lock.unlock()
        for url in toStop {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func register(id: UUID, folderURL: URL, relativePath: String? = nil) {
        _ = retainScope(for: folderURL)
        let captured = ExternalDriveTarget.capture(rootURL: folderURL, displayName: folderURL.lastPathComponent)
        lock.lock()
        let previous = folders[id]
        folders[id] = folderURL
        if let existing = driveTargets[id], existing.canonicalPath == Self.canonicalPath(folderURL), existing.isAvailable {
            driveTargets[id] = existing
        } else {
            driveTargets[id] = captured
        }
        if let relativePath {
            relativePaths[id] = relativePath
        } else {
            relativePaths.removeValue(forKey: id)
        }
        lock.unlock()
        if let previous, Self.canonicalPath(previous) != Self.canonicalPath(folderURL) {
            releaseScopeIfUnused(for: previous, keepURL: nil)
        }
    }

    func unregister(id: UUID, releaseEvenIfMounted: Bool = false, keepURL: URL? = nil) {
        lock.lock()
        let old = folders.removeValue(forKey: id)
        relativePaths.removeValue(forKey: id)
        driveTargets.removeValue(forKey: id)
        lock.unlock()
        if let old {
            if releaseEvenIfMounted {
                releaseScopeIfUnused(for: old, keepURL: keepURL)
            } else {
                releaseScopeIfUnmounted(for: old)
            }
        }
    }

    func rootFolder(for id: UUID) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return folders[id]
    }

    func driveTarget(for id: UUID) -> ExternalDriveTarget? {
        lock.lock()
        let target = driveTargets[id]
        lock.unlock()
        return target?.isAvailable == true ? target : nil
    }

    /// Resolves the machine directory for `id` using an optional stored `relativePath`, or by probing
    /// `<Drive>/HengeMachines/<id>`, `<Drive>/<id>`, `<Drive>` itself, or `<Drive>/HengeMachines`.
    nonisolated static func resolveMachineDirectory(in base: URL, for id: UUID, relativePath: String? = nil) -> URL {
        if let rel = relativePath {
            if rel.isEmpty || rel == "." {
                return base
            }
            guard MachineStorageSafety.validRelativePath(rel) else {
                return base.appendingPathComponent(".henge-invalid-\(id.uuidString)", isDirectory: true)
            }
            return base.appendingPathComponent(rel, isDirectory: true)
        }
        if base.lastPathComponent.lowercased() == id.uuidString.lowercased() {
            return base
        }
        if base.lastPathComponent == "HengeMachines" {
            return base.appendingPathComponent(id.uuidString, isDirectory: true)
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: base.appendingPathComponent("disk.img").path),
           let data = try? Data(contentsOf: base.appendingPathComponent("machine.json")),
           let manifest = try? JSONDecoder().decode(PortableMachineManifest.self, from: data),
           manifest.id == id {
            return base
        }
        let standard = base
            .appendingPathComponent("HengeMachines", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        if fm.fileExists(atPath: standard.path) {
            return standard
        }
        let directChild = base.appendingPathComponent(id.uuidString, isDirectory: true)
        if fm.fileExists(atPath: directChild.appendingPathComponent("disk.img").path) {
            return directChild
        }
        return standard
    }

    func machineDirectory(for id: UUID) -> URL? {
        lock.lock()
        let base = folders[id]
        let rel = relativePaths[id]
        let target = driveTargets[id]
        lock.unlock()
        guard let base, target?.isAvailable == true else { return nil }
        if let rel, !MachineStorageSafety.validRelativePath(rel) { return nil }
        return Self.resolveMachineDirectory(in: base, for: id, relativePath: rel)
    }

    @discardableResult
    func resolveAndRegister(id: UUID, bookmark: Data, relativePath: String? = nil) -> (folder: URL, refreshedBookmark: Data?)? {
        lock.lock()
        let existing = folders[id]
        let existingTarget = driveTargets[id]
        lock.unlock()

        let fm = FileManager.default
        if let existing, existingTarget?.isAvailable == true {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: existing.path, isDirectory: &isDir),
               isDir.boolValue,
               fm.isWritableFile(atPath: existing.path) {
                lock.lock()
                if let relativePath {
                    relativePaths[id] = relativePath
                } else {
                    relativePaths.removeValue(forKey: id)
                }
                lock.unlock()
                return (existing, nil)
            }
            releaseScopeIfUnmounted(for: existing)
        }

        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            _ = retainScope(for: url)
            var isDir: ObjCBool = false
            let reachable = fm.fileExists(atPath: url.path, isDirectory: &isDir)
                && isDir.boolValue
                && fm.isWritableFile(atPath: url.path)

            guard reachable else {
                releaseScopeIfUnmounted(for: url)
                unregister(id: id)
                return nil
            }

            register(id: id, folderURL: url, relativePath: relativePath)
            var refreshed: Data?
            if stale {
                refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            }
            return (url, refreshed)
        } catch {
            unregister(id: id)
            return nil
        }
    }
}

struct ExternalDriveHengeSummary: Equatable {
    let target: ExternalDriveTarget
    var driveName: String { target.displayName }
    var machineCount: Int
    var hasInstallFiles: Bool
    var totalBytes: Int64
    var isEmpty: Bool { machineCount == 0 && !hasInstallFiles && totalBytes == 0 }
}

/// Manages the user-selected external drive folder and active `InstallStorageMode`.
@MainActor
final class ExternalInstallStorage: ObservableObject {
    static let shared = ExternalInstallStorage()

    private static let modeKey = "henge.installStorageMode"
    private static let bookmarkKey = "henge.externalInstallBookmark"
    private static let nameKey = "henge.externalInstallName"

    @Published var mode: InstallStorageMode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            HengeLog.log("storage", "install storage mode set to \(mode.rawValue)")
        }
    }

    @Published private(set) var folderURL: URL?
    @Published private(set) var configuredName: String?
    @Published private(set) var isConnected = false
    @Published private(set) var supportsSparseFiles = true
    @Published private(set) var filesystemType: String?
    @Published private(set) var isClearing = false
    @Published var lastError: String?
    @Published var statusMessage: String?
    private var activeTarget: ExternalDriveTarget?

    private init() {
        if let raw = UserDefaults.standard.string(forKey: Self.modeKey),
           let saved = InstallStorageMode(rawValue: raw) {
            self.mode = saved
        } else {
            self.mode = .internalOnly
        }
        refreshConnection()
    }

    var bookmarkData: Data? {
        UserDefaults.standard.data(forKey: Self.bookmarkKey)
    }

    var isConfigured: Bool {
        bookmarkData != nil
    }

    var effectiveDriveURL: URL? {
        currentDriveTarget()?.rootURL
    }

    func currentDriveTarget() -> ExternalDriveTarget? {
        let candidate: URL?
        if isConnected, let folderURL {
            candidate = folderURL
        } else if isConfigured {
            activeTarget = nil
            return nil
        } else {
            candidate = availableExternalMacRoot()
        }
        guard let candidate else {
            activeTarget = nil
            return nil
        }
        let canonical = ExternalDriveRegistry.canonicalPath(candidate)
        if let activeTarget, activeTarget.canonicalPath == canonical {
            return activeTarget.isAvailable ? activeTarget : nil
        }
        activeTarget = ExternalDriveTarget.capture(rootURL: candidate, displayName: Self.volumeName(at: candidate))
        return activeTarget
    }

    private func availableExternalMacRoot() -> URL? {
        let fm = FileManager.default
        for mac in Machines.shared.all where mac.isExternal && mac.isAvailable {
            if let root = ExternalDriveRegistry.shared.rootFolder(for: mac.id) {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: root.path, isDirectory: &isDir),
                   isDir.boolValue,
                   fm.isWritableFile(atPath: root.path) {
                    return root
                }
            }
        }
        return nil
    }

    var effectiveDriveName: String {
        if let target = currentDriveTarget() { return target.displayName }
        if let configuredName, !configuredName.isEmpty {
            return configuredName
        }
        return Machines.shared.all.first(where: \.isExternal)?.externalDriveName ?? "External SSD"
    }

    var canClearDrive: Bool {
        effectiveDriveURL != nil
    }

    func unbindDriveIfMatching(_ driveURL: URL?, fallbackName: String? = nil) {
        let matchesByURL: Bool = {
            guard let current = folderURL, let driveURL else { return false }
            return ExternalDriveRegistry.isSameVolumeOrPath(current, driveURL)
        }()
        let matchesByName = !isConnected && isConfigured && fallbackName != nil && configuredName == fallbackName
        guard matchesByURL || matchesByName else { return }

        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        folderURL = nil
        activeTarget = nil
        configuredName = nil
        isConnected = false
        filesystemType = nil
        supportsSparseFiles = true
        if mode.needsExternalDrive {
            mode = .internalOnly
        }
    }

    var stagingRoot: URL? {
        folderURL?.appendingPathComponent("HengeInstall", isDirectory: true)
    }

    var externalRestoreImagesDir: URL? {
        stagingRoot?.appendingPathComponent("Restore images", isDirectory: true)
    }

    var externalMachinesRoot: URL? {
        guard let folderURL else { return nil }
        if folderURL.lastPathComponent == "HengeMachines" {
            return folderURL
        }
        return folderURL.appendingPathComponent("HengeMachines", isDirectory: true)
    }

    var freeBytes: Int64 {
        folderURL.map { Self.volumeFreeBytes(at: $0) } ?? 0
    }

    nonisolated static func volumeFreeBytes(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let regular = values.volumeAvailableCapacity, regular > 0 {
                return Int64(regular)
            }
        }
        var st = statvfs()
        if statvfs(url.path, &st) == 0 {
            let (bytes, overflow) = UInt64(st.f_bavail).multipliedReportingOverflow(by: UInt64(st.f_frsize))
            return overflow ? Int64.max : Int64(min(bytes, UInt64(Int64.max)))
        }
        return 0
    }

    nonisolated static func volumeTotalBytes(at url: URL) -> Int64 {
        if let total = (try? url.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity, total > 0 {
            return Int64(total)
        }
        var st = statvfs()
        if statvfs(url.path, &st) == 0 {
            let (bytes, overflow) = UInt64(st.f_blocks).multipliedReportingOverflow(by: UInt64(st.f_frsize))
            return overflow ? Int64.max : Int64(min(bytes, UInt64(Int64.max)))
        }
        return 0
    }

    nonisolated static func filesystemInfo(at url: URL) -> (name: String?, supportsSparse: Bool) {
        let resourceSparse = (try? url.resourceValues(forKeys: [.volumeSupportsSparseFilesKey]))?.volumeSupportsSparseFiles
        var st = statfs()
        var rawFS: String?
        if statfs(url.path, &st) == 0 {
            rawFS = withUnsafePointer(to: &st.f_fstypename) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) {
                    String(cString: $0)
                }
            }.lowercased()
        }
        let prettyName: String? = {
            guard let rawFS, !rawFS.isEmpty else { return nil }
            switch rawFS {
            case "apfs": return "APFS"
            case "exfat": return "exFAT"
            case "msdos", "fat32": return "FAT32"
            case "hfs": return "HFS+"
            case "ntfs": return "NTFS"
            default: return rawFS.uppercased()
            }
        }()
        let sparse: Bool
        if let resourceSparse {
            sparse = resourceSparse
        } else if let rawFS {
            sparse = (rawFS == "apfs")
        } else {
            sparse = true
        }
        return (prettyName, sparse)
    }

    nonisolated static func volumeName(at url: URL) -> String {
        let vol = ((try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let last = url.lastPathComponent
        if !vol.isEmpty && !last.isEmpty && last != "/" && last != vol {
            return "\(vol) / \(last)"
        }
        if !vol.isEmpty { return vol }
        return last.isEmpty ? "External Drive" : last
    }

    nonisolated static func directoryBytes(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in e {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey])
            guard vals?.isRegularFile == true else { continue }
            if let allocated = vals?.totalFileAllocatedSize, allocated > 0 {
                total += Int64(allocated)
            } else if let size = vals?.fileSize, size > 0 {
                total += Int64(size)
            }
        }
        return total
    }

    @discardableResult
    func selectFolder(_ pickedURL: URL) -> Bool {
        guard !isClearing && !Installer.shared.busy && !Machines.shared.isBusy && !Machines.isVMRunning else {
            lastError = "Wait for the current operation to finish before changing the external SSD folder."
            return false
        }
        lastError = nil
        statusMessage = nil
        _ = ExternalDriveRegistry.shared.retainScope(for: pickedURL)

        let probe = pickedURL.appendingPathComponent(".henge_probe_\(UUID().uuidString)")
        do {
            try Data().write(to: probe)
            try? FileManager.default.removeItem(at: probe)
        } catch {
            ExternalDriveRegistry.shared.releaseScopeIfUnused(for: pickedURL, keepURL: folderURL)
            lastError = "This folder is not writable (for example, read-only NTFS). Format the external SSD as APFS or exFAT and select it again."
            HengeLog.log("storage", "selected folder not writable (\(pickedURL.path)): \(error.localizedDescription)")
            return false
        }

        do {
            let previousURL = folderURL
            let data = try pickedURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            let name = Self.volumeName(at: pickedURL)
            let fsInfo = Self.filesystemInfo(at: pickedURL)
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
            UserDefaults.standard.set(name, forKey: Self.nameKey)
            folderURL = pickedURL
            activeTarget = nil
            configuredName = name
            isConnected = true
            filesystemType = fsInfo.name
            supportsSparseFiles = fsInfo.supportsSparse
            if let previousURL, ExternalDriveRegistry.canonicalPath(previousURL) != ExternalDriveRegistry.canonicalPath(pickedURL) {
                ExternalDriveRegistry.shared.releaseScopeIfUnused(for: previousURL, keepURL: pickedURL)
            }
            if mode == .internalOnly {
                mode = .externalStaging
            }
            cleanupStaleRestoreDirs()
            Machines.shared.refreshExternalMachines(clearEjectedOnConfiguredDrive: true)
            HengeLog.log("storage", "selected external folder \(name) (fs=\(fsInfo.name ?? "?"), sparse=\(fsInfo.supportsSparse), free=\(ByteText.string(UInt64(max(freeBytes, 0)))))")
            return true
        } catch {
            ExternalDriveRegistry.shared.releaseScopeIfUnused(for: pickedURL, keepURL: folderURL)
            lastError = "Could not save access permissions for this folder (\(error.localizedDescription))."
            HengeLog.log("storage", "bookmark creation failed: \(error.localizedDescription)")
            return false
        }
    }

    func refreshConnection() {
        if Installer.shared.busy, let url = folderURL {
            var isDir: ObjCBool = false
            let alive = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                && isDir.boolValue
                && FileManager.default.isWritableFile(atPath: url.path)
            if alive {
                isConnected = true
                return
            }
        }

        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else {
            folderURL = nil
            configuredName = nil
            isConnected = false
            filesystemType = nil
            supportsSparseFiles = true
            return
        }

        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            _ = ExternalDriveRegistry.shared.retainScope(for: url)

            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                && isDir.boolValue
                && FileManager.default.isWritableFile(atPath: url.path)

            if exists {
                folderURL = url
                isConnected = true
                let name = Self.volumeName(at: url)
                let fsInfo = Self.filesystemInfo(at: url)
                configuredName = name
                filesystemType = fsInfo.name
                supportsSparseFiles = fsInfo.supportsSparse
                UserDefaults.standard.set(name, forKey: Self.nameKey)
                if stale, let refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    UserDefaults.standard.set(refreshed, forKey: Self.bookmarkKey)
                }
            } else {
                ExternalDriveRegistry.shared.releaseScopeIfUnmounted(for: url)
                folderURL = nil
                isConnected = false
                configuredName = UserDefaults.standard.string(forKey: Self.nameKey)
            }
        } catch {
            folderURL = nil
            isConnected = false
            configuredName = UserDefaults.standard.string(forKey: Self.nameKey)
        }
    }

    func clearFolder() {
        _ = safeEjectDrive()
    }

    func inspectHengeDataOnDrive() -> ExternalDriveHengeSummary? {
        refreshConnection()
        guard let target = currentDriveTarget() else {
            lastError = "The external SSD is not connected or cannot be read. Make sure the drive is plugged in and try again."
            return nil
        }
        let root = target.rootURL
        let fm = FileManager.default
        let rootIsPortableMac = Machines.isValidPortableFolder(root)
        let machinesRoot: URL? = {
            if rootIsPortableMac { return nil }
            if root.lastPathComponent == "HengeMachines" { return root }
            return root.appendingPathComponent("HengeMachines", isDirectory: true)
        }()
        let stagingDir: URL? = {
            if rootIsPortableMac || root.lastPathComponent == "HengeMachines" { return nil }
            return root.appendingPathComponent("HengeInstall", isDirectory: true)
        }()

        var seenPaths = Set<String>()
        var machineCount = 0
        var totalBytes: Int64 = 0

        for mac in Machines.shared.all where mac.isExternal && mac.isAvailable {
            let dir = mac.directory
            if MachineStorageSafety.isOwnedMachineDirectory(dir, within: root) {
                let canon = ExternalDriveRegistry.canonicalPath(dir)
                if seenPaths.insert(canon).inserted {
                    machineCount += 1
                    totalBytes += Machines.knownMachineBytes(in: dir)
                }
            }
        }

        let canonRoot = ExternalDriveRegistry.canonicalPath(root)
        if !seenPaths.contains(canonRoot) &&
            MachineStorageSafety.isOwnedMachineDirectory(root, within: root) {
            let bytes = Machines.knownMachineBytes(in: root)
            if bytes > 0 || rootIsPortableMac {
                seenPaths.insert(canonRoot)
                machineCount += 1
                totalBytes += bytes
            }
        }

        if let machinesRoot,
           MachineStorageSafety.isSafeDirectory(machinesRoot, within: root),
           let children = try? fm.contentsOfDirectory(at: machinesRoot, includingPropertiesForKeys: nil) {
            for child in children {
                let canon = ExternalDriveRegistry.canonicalPath(child)
                guard !seenPaths.contains(canon) else { continue }
                guard MachineStorageSafety.isOwnedMachineDirectory(child, within: root) else { continue }
                let bytes = Machines.knownMachineBytes(in: child)
                if bytes > 0 || Machines.isValidPortableFolder(child) {
                    seenPaths.insert(canon)
                    machineCount += 1
                    totalBytes += bytes
                }
            }
        }

        var hasInstallFiles = false
        if let stagingDir, MachineStorageSafety.isSafeDirectory(stagingDir, within: root) {
            hasInstallFiles = true
            totalBytes += Self.directoryBytes(stagingDir)
        }

        return ExternalDriveHengeSummary(
            target: target,
            machineCount: machineCount,
            hasInstallFiles: hasInstallFiles,
            totalBytes: totalBytes
        )
    }

    @discardableResult
    func safeEjectDrive() -> Bool {
        guard !Machines.isVMRunning && !Machines.shared.isBusy && !isClearing else {
            lastError = "Shut down any running macOS and wait for current operations to finish before safely ejecting."
            return false
        }
        refreshConnection()
        let target = currentDriveTarget()
        let driveName = target?.displayName ?? configuredName ?? "External SSD"
        if let target {
            _ = Machines.shared.ejectAllExternalMacs(on: target.rootURL, markAsExplicitlyEjected: false, keepURL: nil)
            ExternalDriveRegistry.shared.forceReleaseAllScopes(matching: target.rootURL)
        }
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        folderURL = nil
        activeTarget = nil
        configuredName = nil
        isConnected = false
        filesystemType = nil
        supportsSparseFiles = true
        lastError = nil
        mode = .internalOnly
        statusMessage = "Safely ejected \"\(driveName)\". All data on the SSD remains intact—you can now safely unplug the USB-C drive."
        HengeLog.log("storage", "safely ejected external drive \(driveName)")
        return true
    }

    func clearAllHengeDataOnDrive(
        confirmed summary: ExternalDriveHengeSummary,
        onComplete: @escaping (Bool) -> Void = { _ in }
    ) {
        guard !isClearing else { onComplete(false); return }
        guard !Machines.isVMRunning && !Machines.shared.isBusy else {
            lastError = "Shut down any running macOS and wait for current operations to finish before clearing iDream data on the external SSD."
            onComplete(false)
            return
        }
        refreshConnection()
        guard let current = currentDriveTarget(), current == summary.target, current.isAvailable else {
            lastError = "The external SSD changed or disconnected. To protect your data, reconfirm the target drive before clearing."
            onComplete(false)
            return
        }
        let target = summary.target
        let root = target.rootURL

        let driveName = target.displayName
        let rootIsPortableMac = Machines.isValidPortableFolder(root)
        let machinesRoot: URL? = {
            if rootIsPortableMac { return nil }
            if root.lastPathComponent == "HengeMachines" { return root }
            return root.appendingPathComponent("HengeMachines", isDirectory: true)
        }()
        let stagingDir: URL? = {
            if rootIsPortableMac || root.lastPathComponent == "HengeMachines" { return nil }
            return root.appendingPathComponent("HengeInstall", isDirectory: true)
        }()

        var seen = Set<String>()
        var targets: [(dir: URL, allowRemoveDir: Bool, approvedRoot: URL)] = []
        let canonRoot = ExternalDriveRegistry.canonicalPath(root)
        for mac in Machines.shared.all where mac.isExternal && mac.isAvailable {
            if MachineStorageSafety.isOwnedMachineDirectory(mac.directory, within: root) {
                let dir = mac.directory
                let canon = ExternalDriveRegistry.canonicalPath(dir)
                if seen.insert(canon).inserted {
                    let allowRemove = mac.externalRelativePath != "." && canon != canonRoot
                    targets.append((dir: dir, allowRemoveDir: allowRemove, approvedRoot: root))
                }
            }
        }

        if !seen.contains(canonRoot) &&
            MachineStorageSafety.isOwnedMachineDirectory(root, within: root) {
            seen.insert(canonRoot)
            targets.append((dir: root, allowRemoveDir: false, approvedRoot: root))
        }

        isClearing = true
        lastError = nil
        statusMessage = nil

        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var freedBytes: Int64 = 0
            var errs: [String] = []
            var handledPaths = Set<String>()
            var clearedPaths = Set<String>()

            for machine in targets {
                let canon = ExternalDriveRegistry.canonicalPath(machine.dir)
                handledPaths.insert(canon)
                do {
                    freedBytes += try Machines.safelyDeleteMachineFiles(
                        in: machine.dir, allowRemovingDirectory: machine.allowRemoveDir,
                        approvedRoot: machine.approvedRoot, validating: target
                    )
                    clearedPaths.insert(canon)
                } catch {
                    errs.append("\(machine.dir.lastPathComponent): \(error.localizedDescription)")
                }
            }

            if let machinesRoot,
               MachineStorageSafety.isSafeDirectory(machinesRoot, within: root),
               let children = try? fm.contentsOfDirectory(at: machinesRoot, includingPropertiesForKeys: nil) {
                for child in children {
                    let canon = ExternalDriveRegistry.canonicalPath(child)
                    guard !handledPaths.contains(canon) else { continue }
                    guard MachineStorageSafety.isOwnedMachineDirectory(child, within: root) else { continue }
                    handledPaths.insert(canon)
                    do {
                        freedBytes += try Machines.safelyDeleteMachineFiles(
                            in: child, allowRemovingDirectory: true, approvedRoot: root, validating: target
                        )
                        clearedPaths.insert(canon)
                    } catch {
                        errs.append("\(child.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }

            var removedStaging = false
            if let stagingDir, MachineStorageSafety.isSafeDirectory(stagingDir, within: root) {
                do {
                    let bytes = try MachineStorageSafety.clearInstallStaging(stagingDir, approvedRoot: root, validating: target)
                    freedBytes += bytes
                    removedStaging = bytes > 0 || !fm.fileExists(atPath: stagingDir.path)
                } catch {
                    errs.append("HengeInstall: \(error.localizedDescription)")
                }
            }

            let finalFreed = freedBytes
            let finalErrors = errs
            let finalRemovedStaging = removedStaging
            let finalClearedPaths = clearedPaths
            let nothingHandled = handledPaths.isEmpty && !finalRemovedStaging

            await MainActor.run {
                self.isClearing = false
                _ = Machines.shared.ejectAllExternalMacs(
                    on: root, markAsExplicitlyEjected: false, keepURL: self.folderURL,
                    onlyDirectories: finalClearedPaths
                )
                self.refreshConnection()
                if !finalErrors.isEmpty {
                    self.lastError = "Some errors occurred while clearing: \(finalErrors.joined(separator: "; "))"
                    HengeLog.log("storage", "clear external drive partial error: \(finalErrors.joined(separator: "; "))")
                    onComplete(false)
                } else if finalFreed == 0 && nothingHandled {
                    self.statusMessage = "No iDream virtual machines or installer files were found on \"\(driveName)\" (your personal files were not touched)."
                    HengeLog.log("storage", "cleared external drive \(driveName): nothing to remove")
                    onComplete(true)
                } else {
                    self.statusMessage = "Cleared iDream data on \"\(driveName)\", freeing \(ByteText.string(UInt64(max(finalFreed, 0)))). All other personal files on the SSD remain intact."
                    HengeLog.log("storage", "cleared external drive \(driveName): freed \(finalFreed) bytes")
                    onComplete(true)
                }
            }
        }
    }

    func preexistingImage(for r: MacOSRelease) -> URL? {
        guard let root = folderURL else { return nil }
        let candidates = [
            root.appendingPathComponent(r.url.lastPathComponent),
            root.appendingPathComponent("\(r.id).ipsw")
        ]
        for candidate in candidates {
            if RestoreImageValidation.shared.validatedSize(of: candidate, expectedBuild: r.id) != nil {
                return candidate
            }
        }
        return nil
    }

    func cleanupStaleRestoreDirs(force: Bool = false) {
        guard Installer.shared.canCleanStaging, let root = stagingRoot,
              let approvedRoot = folderURL, let target = currentDriveTarget() else { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("restore-")
            && UUID(uuidString: String(item.lastPathComponent.dropFirst(8))) != nil {
            _ = try? MachineStorageSafety.removeManagedDirectory(item, approvedRoot: approvedRoot, validating: target)
        }
    }

    func cleanupEmptyStagingIfUnused(force: Bool = false) {
        guard Installer.shared.canCleanStaging, let root = stagingRoot,
              let approvedRoot = folderURL, let target = currentDriveTarget() else { return }
        cleanupStaleRestoreDirs(force: force)
        let fm = FileManager.default
        if let imagesDir = externalRestoreImagesDir,
           let items = try? fm.contentsOfDirectory(atPath: imagesDir.path),
           items.isEmpty {
            MachineStorageSafety.removeEmptyDirectory(imagesDir, within: approvedRoot, validating: target)
        }
        if let items = try? fm.contentsOfDirectory(atPath: root.path),
           items.isEmpty {
            MachineStorageSafety.removeEmptyDirectory(root, within: approvedRoot, validating: target)
        }
    }
}
