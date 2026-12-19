import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Mac apps without macOS (experimental): apps and programs brought in from a .dmg or an .app and run through
/// Henge's translation layer (tl/), inside Henge, with no Mac started. Today that is command-line programs; an app
/// that draws with AppKit, SwiftUI or Mac Catalyst is listed with what it would need.
enum MacAppsFeature {
    static let key = "henge.macApps"
}

struct MacApp: Identifiable, Hashable {
    let url: URL
    let name: String
    let identifier: String
    let minMacOS: String
    let executable: String
    let arm64: Bool
    let intel: Bool
    let kind: Int32
    var id: String { url.path }

    init?(url: URL) {
        var info = HengeTlInfo()
        var err = [CChar](repeating: 0, count: 256)
        guard henge_tl_info(url.path, &info, &err, err.count) == 0 else { return nil }
        self.url = url
        name = withUnsafeBytes(of: info.name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        identifier = withUnsafeBytes(of: info.identifier) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        minMacOS = withUnsafeBytes(of: info.min_macos) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        executable = withUnsafeBytes(of: info.executable) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        arm64 = info.arm64 != 0
        intel = info.x86_64 != 0
        kind = info.kind
    }

    var canRun: Bool { kind == Int32(HENGE_TL_PROGRAM.rawValue) }
    /// An AppKit app opens against Henge's own AppKit (experimental: browsers built on Chromium are what it is made for).
    var canOpenWindowed: Bool { kind == Int32(HENGE_TL_APPKIT.rawValue) && arm64 }

    var verdict: (title: String, detail: String) {
        switch UInt32(kind) {
        case HENGE_TL_PROGRAM.rawValue:
            return ("Run Without macOS (Experimental)",
                    "Headless command-line tool: iDream can load and run it directly without booting a virtual machine.")
        case HENGE_TL_SWIFTUI.rawValue:
            return ("Not Yet Supported: SwiftUI App",
                    "Standalone execution for the SwiftUI components used by this app is not yet complete. Open it inside a virtual Mac instead.")
        case HENGE_TL_CATALYST.rawValue:
            return ("Not Yet Supported: Mac Catalyst App",
                    "Standalone window translation is still in development. Open it inside a virtual Mac instead.")
        case HENGE_TL_APPKIT.rawValue:
            return ("Experimental: AppKit Windowed App",
                    "iDream emulates AppKit to render windows, primarily tested with Chromium / Electron / CEF browsers and tools; other apps may exit early.")
        default:
            return ("Intel (x86_64) Only",
                    "Missing native Apple Silicon (arm64) code. Run it inside a virtual Mac using Rosetta.")
        }
    }

    var kindSymbol: String {
        switch UInt32(kind) {
        case HENGE_TL_PROGRAM.rawValue: return "terminal"
        case HENGE_TL_INTEL.rawValue: return "cpu"
        default: return "macwindow"
        }
    }
}

struct MacTarArchive: Identifiable, Hashable {
    let url: URL
    let size: Int64
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
}

@MainActor
final class MacAppsStore: ObservableObject {
    static let shared = MacAppsStore()
    @Published private(set) var apps: [MacApp] = []
    @Published private(set) var archives: [MacTarArchive] = []
    @Published var busy: String?
    @Published var problem: String?

    static var folder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Mac Apps", isDirectory: true)
    }

    func reload() {
        let folder = Self.folder
        let shared = Sharing.folder
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? fm.createDirectory(at: shared, withIntermediateDirectories: true)
            var candidates: [URL] = []
            var tarCandidates: [URL] = []
            for dir in [folder, shared] {
                let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey])) ?? []
                for item in items where !item.lastPathComponent.hasPrefix(".") && item.pathExtension != "txt" {
                    if item.pathExtension.lowercased() == "tar" {
                        tarCandidates.append(item)
                        continue
                    }
                    candidates.append(item)
                    if dir == shared && item.pathExtension.lowercased() != "app" && item.lastPathComponent != "MacHome" {
                        let sub = (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: [.fileSizeKey])) ?? []
                        for s in sub where !s.lastPathComponent.hasPrefix(".") {
                            let ext = s.pathExtension.lowercased()
                            if ext == "app" { candidates.append(s) }
                            else if ext == "tar" { tarCandidates.append(s) }
                        }
                    }
                }
            }
            var seen = Set<String>()
            let found = candidates.filter { seen.insert($0.standardizedFileURL.path).inserted }
                .compactMap(MacApp.init(url:))
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            var seenTar = Set<String>()
            let foundTars = tarCandidates.filter { seenTar.insert($0.standardizedFileURL.path).inserted }
                .map { u -> MacTarArchive in
                    let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    return MacTarArchive(url: u, size: sz)
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            await MainActor.run {
                self.apps = found
                self.archives = foundTars
            }
        }
    }

    func extractTar(_ url: URL, deleteAfter: Bool) {
        guard busy == nil else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let name = url.lastPathComponent
        busy = L10n.format("Extracting %@…", name)
        problem = nil
        let folder = Self.folder
        let srcDir = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let sharedPath = Sharing.folder.resolvingSymlinksInPath().standardizedFileURL.path
        let inShared = (srcDir == sharedPath || srcDir.hasPrefix(sharedPath + "/"))
        let dest = inShared ? url.deletingLastPathComponent() : folder
        Task.detached(priority: .userInitiated) {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try? FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            let poller = Task {
                while !Task.isCancelled {
                    var d: UInt64 = 0
                    var t: UInt64 = 0
                    henge_tl_tar_progress(&d, &t)
                    if t > 0 {
                        let pct = min(100, Int((Double(d) / Double(t)) * 100.0))
                        let ds = ByteCountFormatter.string(fromByteCount: Int64(min(d, UInt64(Int64.max))), countStyle: .file)
                        let ts = ByteCountFormatter.string(fromByteCount: Int64(min(t, UInt64(Int64.max))), countStyle: .file)
                        await MainActor.run {
                            if !Task.isCancelled && self.busy != nil {
                                self.busy = L10n.format("Extracting %@… %@ (%@ / %@)", name, "\(pct)%", ds, ts)
                            }
                        }
                    }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
            var err = [CChar](repeating: 0, count: 512)
            let n = henge_tl_import_tar(url.path, dest.path, &err, err.count)
            poller.cancel()
            var trouble: String?
            if n <= 0 {
                trouble = String(cString: err)
            } else if deleteAfter {
                try? FileManager.default.removeItem(at: url)
            }
            HengeLog.log("macapps", "tar \(name) -> \(dest.path): \(n) entries\(n <= 0 ? " (\(trouble ?? ""))" : "")\(n > 0 && deleteAfter ? " (deleted archive)" : "")")
            let found = trouble
            await MainActor.run {
                self.busy = nil
                self.problem = found
                self.reload()
            }
        }
    }

    /// A .dmg (its apps and programs are copied out), a .tar (unpacked preserving symlinks & +x), an .app, or a lone program.
    func bring(in url: URL) {
        if url.pathExtension.lowercased() == "tar" {
            extractTar(url, deleteAfter: false)
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        busy = L10n.format("Importing %@…", url.lastPathComponent)
        problem = nil
        let folder = Self.folder
        Task.detached(priority: .userInitiated) {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var trouble: String?
            if url.pathExtension.lowercased() == "dmg" {
                var err = [CChar](repeating: 0, count: 512)
                let copied = henge_tl_import_dmg(url.path, folder.path, &err, err.count)
                if copied <= 0 { trouble = String(cString: err) }
                HengeLog.log("macapps", "\(url.lastPathComponent): \(copied) items copied\(copied <= 0 ? " (\(String(cString: err)))" : "")")
            } else {
                let to = folder.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: to)
                do { try FileManager.default.copyItem(at: url, to: to) } catch { trouble = error.localizedDescription }
                if trouble == nil, MacApp(url: to) == nil {
                    try? FileManager.default.removeItem(at: to)
                    trouble = L10n.format("%@ is not a valid Mac app or executable.", url.lastPathComponent)
                }
            }
            let found = trouble
            await MainActor.run {
                self.busy = nil
                self.problem = found
                self.reload()
            }
        }
    }

    func addSamples() {
        guard let samples = Bundle.main.url(forResource: "tl-samples", withExtension: "dmg") else {
            problem = "Sample programs are not included in this build."
            return
        }
        bring(in: samples)
    }

    func delete(_ app: MacApp) {
        try? FileManager.default.removeItem(at: app.url)
        try? FileManager.default.removeItem(at: Self.output(for: app))
        reload()
    }

    /// What a program printed, beside it (visible in Files, for a run that ended Henge).
    static func output(for app: MacApp) -> URL {
        folder.appendingPathComponent("\(app.url.lastPathComponent) output.txt")
    }
}

/// The list: what was brought in, and a way to bring in more.
struct MacAppsView: View {
    @ObservedObject private var store = MacAppsStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var interfaceLocale
    @State private var picking = false
    @State private var pendingTar: MacTarArchive?

    var body: some View {
        let _ = interfaceLocale
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    Text(L10n.text("Run select Mac programs without booting a virtual Mac using iDream's built-in translation layer. Headless command-line tools are supported; windowed apps are experimental."))
                        .font(.system(size: 14)).foregroundStyle(Desk.dim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4).padding(.bottom, 12)
                    if let busy = store.busy { NoticeRow(symbol: "arrow.down.circle.fill", text: busy) }
                    if let problem = store.problem { NoticeRow(symbol: "exclamationmark.triangle.fill", text: problem, tint: Desk.warn) }
                    if !store.archives.isEmpty {
                        DeskHeading(L10n.text("Archives (.tar)"))
                        ForEach(store.archives) { tar in
                            Button { pendingTar = tar } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "doc.zipper").font(.system(size: 22)).foregroundStyle(Desk.accent).frame(width: 34)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(tar.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Desk.text).lineLimit(1)
                                        Text(L10n.format("Tap to extract (%@)", tar.sizeText)).font(.system(size: 13)).foregroundStyle(Desk.dim).lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.down.doc").font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.faint)
                                }
                                .padding(16).deskCard()
                            }
                            .buttonStyle(.plain)
                            .disabled(store.busy != nil)
                            .padding(.bottom, 10)
                        }
                    }
                    if store.apps.isEmpty && store.archives.isEmpty && store.busy == nil {
                        VStack(spacing: 10) {
                            Image(systemName: "shippingbox").font(.system(size: 34)).foregroundStyle(Desk.faint)
                            Text(L10n.text("No Imported Programs")).font(.system(size: 17, weight: .semibold))
                            Text(L10n.text("Import a .dmg or .app from the Files app, or add the built-in sample programs to test."))
                                .font(.system(size: 14)).foregroundStyle(Desk.dim).multilineTextAlignment(.center)
                        }
                        .padding(28).frame(maxWidth: .infinity).deskCard()
                    }
                    ForEach(store.apps) { app in
                        NavigationLink(value: app) { MacAppRow(app: app) }.buttonStyle(.plain).padding(.bottom, 10)
                    }
                    Button(L10n.text("Add Sample Programs")) { store.addSamples() }
                        .buttonStyle(DeskButtonStyle()).padding(.top, 8)
                }
                .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
            }
            .background(Desk.page)
            .navigationTitle("Mac App")
            .navigationDestination(for: MacApp.self) { MacAppRunView(app: $0) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Done")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { picking = true } label: { Image(systemName: "plus") }.accessibilityLabel(L10n.text("Import Mac App"))
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.diskImage, .applicationBundle, .folder, .unixExecutable, .data] + [UTType(filenameExtension: "tar")].compactMap { $0 }) { result in
                if case let .success(url) = result { store.bring(in: url) }
            }
            .confirmationDialog(
                L10n.format("Extract \"%@\"?", pendingTar?.name ?? ""),
                isPresented: Binding(get: { pendingTar != nil }, set: { if !$0 { pendingTar = nil } }),
                titleVisibility: .visible
            ) {
                Button(L10n.text("Extract & Delete Archive")) {
                    if let tar = pendingTar { pendingTar = nil; store.extractTar(tar.url, deleteAfter: true) }
                }
                Button(L10n.text("Extract & Keep Archive")) {
                    if let tar = pendingTar { pendingTar = nil; store.extractTar(tar.url, deleteAfter: false) }
                }
                Button(L10n.text("Cancel"), role: .cancel) { pendingTar = nil }
            } message: {
                Text(L10n.text("Unpacks files, symlinks, and executable permissions right in place."))
            }
            .onAppear { store.reload() }
        }
    }
}

private struct MacAppRow: View {
    let app: MacApp
    @Environment(\.locale) private var interfaceLocale
    var body: some View {
        let _ = interfaceLocale
        HStack(spacing: 14) {
            Image(systemName: app.kindSymbol).font(.system(size: 22)).foregroundStyle(app.canRun ? Desk.accent : Desk.faint).frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Desk.text).lineLimit(1)
                Text(L10n.text(app.verdict.title)).font(.system(size: 13)).foregroundStyle(app.canRun ? Desk.good : Desk.dim).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Desk.faint)
        }
        .padding(16).deskCard()
    }
}

/// One app or program: what it is, and Run for a program, with what it printed.
struct MacAppRunView: View {
    private enum RunResult {
        case failed(String)
        case finished(Int)

        var text: String {
            switch self {
            case .failed(let reason):
                return L10n.format("Unable to run: %@", reason)
            case .finished(let code):
                return L10n.format("Exited (code %@).", String(describing: code))
            }
        }
    }

    let app: MacApp
    @ObservedObject private var store = MacAppsStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var interfaceLocale
    @State private var running = false
    @State private var output = ""
    @State private var result: RunResult?
    @State private var confirmDelete = false
    @State private var showScreen = false
    @AppStorage("henge.tl.poolMB") private var poolMB = 8192
    @AppStorage("henge.tl.cpuCores") private var cpuCores = 6
    @AppStorage("henge.tl.gpuCores") private var gpuCores = 6
    @AppStorage("henge.tl.resAuto") private var resAuto = true
    @AppStorage("henge.tl.resW") private var resW = 0
    @AppStorage("henge.tl.resH") private var resH = 0
    @State private var customWidthText = ""
    @State private var customHeightText = ""

    private var defaultRes: (Int, Int) {
        let nb = UIScreen.main.nativeBounds
        let w = max(640, (Int((max(nb.width, nb.height) * 0.5).rounded()) / 2) * 2)
        let h = max(480, (Int((min(nb.width, nb.height) * 0.5).rounded()) / 2) * 2)
        return (w, h)
    }
    private var effectiveResW: Int { resW > 0 ? resW : defaultRes.0 }
    private var effectiveResH: Int { resH > 0 ? resH : defaultRes.1 }

    var body: some View {
        let _ = interfaceLocale
        ScrollView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text(app.verdict.title)).font(.system(size: 17, weight: .semibold)).foregroundStyle(app.canRun ? Desk.good : Desk.text)
                    Text(L10n.text(app.verdict.detail)).font(.system(size: 14)).foregroundStyle(Desk.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(17).deskCard()

                DeskHeading(L10n.text("About"))
                VStack(alignment: .leading, spacing: 6) {
                    if !app.identifier.isEmpty { LabeledContent(L10n.text("Identifier"), value: app.identifier) }
                    LabeledContent(L10n.text("Architecture"), value: [app.arm64 ? "Apple Silicon" : nil, app.intel ? "Intel" : nil].compactMap { $0 }.joined(separator: L10n.text(" and ")))
                    if !app.minMacOS.isEmpty { LabeledContent(L10n.text("Minimum macOS"), value: L10n.format("%@ or later", app.minMacOS)) }
                }
                .font(.system(size: 15)).padding(17).deskCard()

                if app.canRun {
                    Button(running ? L10n.text("Running…") : L10n.text("Run")) { run() }
                        .buttonStyle(DeskButtonStyle()).disabled(running || (result == nil && henge_tl_ran_program() != 0)).padding(.top, 16)
                    Text(L10n.text("Only one standalone program can run per iDream launch. Force-quit and reopen iDream before running another program or booting a virtual Mac."))
                        .font(.system(size: 13)).foregroundStyle(Desk.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    if result != nil || !output.isEmpty {
                        DeskHeading(L10n.text("Output"))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(output.isEmpty ? L10n.text("(No output)") : output)
                                .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let result { Text(result.text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Desk.dim) }
                        }
                        .padding(17).deskCard()
                    }
                }
                if app.canOpenWindowed {
                    DeskHeading(L10n.text("Launch Profile"))
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 12) {
                            let currentRAMMB = min(max(Device.memoryChoicesMB.lowerBound, poolMB), Device.memoryChoicesMB.upperBound)
                            HStack(alignment: .firstTextBaseline) {
                                Text(GuestRAMBudget.text(currentRAMMB))
                                    .font(.system(size: 26, weight: .bold))
                                Spacer()
                                Text(Entitlements.increasedMemory ? L10n.text("Max memory active") : L10n.text("Max memory not unlocked"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Entitlements.increasedMemory ? Desk.dim : Desk.warn)
                                    .multilineTextAlignment(.trailing)
                            }
                            Stepper(
                                L10n.text("Memory Capacity"),
                                value: Binding(
                                    get: { currentRAMMB },
                                    set: { poolMB = $0 }
                                ),
                                in: Device.memoryChoicesMB,
                                step: GuestRAMBudget.stepMB
                            )
                            .font(.system(size: 16))
                            HStack(spacing: 8) {
                                ForEach(Device.quickRAMChoicesGB, id: \.self) { gb in
                                    let selected = currentRAMMB == gb * 1024
                                    Button("\(gb) GB") {
                                        poolMB = gb * 1024
                                    }
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selected ? Desk.accent : Desk.raised.opacity(0.6), in: Capsule())
                                    .foregroundStyle(selected ? Color.white : Desk.text)
                                }
                            }
                            Button {
                                poolMB = Device.adaptiveGuestRAMMB
                            } label: {
                                Label(
                                    Device.memoryBudget.physicalRAMMB > Device.memoryChoicesMB.upperBound
                                        ? L10n.text("Allocate Max Limit (16 GB)")
                                        : L10n.format("Allocate All Physical RAM (%@)", String(describing: GuestRAMBudget.text(Device.adaptiveGuestRAMMB))),
                                    systemImage: "memorychip.fill"
                                )
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Desk.accentLight)
                            }
                            if !Entitlements.increasedMemory {
                                Button {
                                    MoreRamCoordinator.shared.showSheet = true
                                } label: {
                                    Label(L10n.text("Unlock Max Memory…"), systemImage: "memorychip")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Desk.warn)
                                }
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(L10n.text("CPU Cores (sysctl hint)"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Desk.dim)
                                Spacer()
                                Text(cpuCores == 0 ? L10n.text("Auto") : "\(cpuCores)")
                                    .font(.system(size: 20, weight: .bold))
                            }
                            Stepper(
                                L10n.text("CPU Cores"),
                                value: $cpuCores,
                                in: 0...16,
                                step: 1
                            )
                            .font(.system(size: 16))
                            HStack(spacing: 8) {
                                ForEach([0, 4, 6, 8, 10], id: \.self) { count in
                                    let selected = cpuCores == count
                                    Button(count == 0 ? L10n.text("Auto") : "\(count)") {
                                        cpuCores = count
                                    }
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selected ? Desk.accent : Desk.raised.opacity(0.6), in: Capsule())
                                    .foregroundStyle(selected ? Color.white : Desk.text)
                                }
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(L10n.text("GPU Cores (reported)"))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Desk.dim)
                                Spacer()
                                Text(gpuCores == 0 ? L10n.text("Auto") : "\(gpuCores)")
                                    .font(.system(size: 20, weight: .bold))
                            }
                            Stepper(
                                L10n.text("GPU Cores"),
                                value: $gpuCores,
                                in: 0...20,
                                step: 1
                            )
                            .font(.system(size: 16))
                            HStack(spacing: 8) {
                                ForEach([0, 6, 8, 10], id: \.self) { count in
                                    let selected = gpuCores == count
                                    Button(count == 0 ? L10n.text("Auto") : "\(count)") {
                                        gpuCores = count
                                    }
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selected ? Desk.accent : Desk.raised.opacity(0.6), in: Capsule())
                                    .foregroundStyle(selected ? Color.white : Desk.text)
                                }
                            }
                            Text(L10n.text("Hardware Metal cores cannot be disabled; GPU count spoofs system_profiler. Use resolution below to reduce real GPU load."))
                                .font(.system(size: 12)).foregroundStyle(Desk.dim)
                        }
                    }
                    .padding(17).deskCard()

                    DeskHeading(L10n.text("Display Resolution"))
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(L10n.text("Auto (Match Device)"), isOn: $resAuto)
                            .font(.system(size: 16))
                        if !resAuto {
                            let resolutionGroups: [(String, [(String, Int, Int)])] = [
                                ("iPad Pro 13″ (M5)", [("100%", 2752, 2064), ("60%", 1652, 1238), ("50%", 1376, 1032)]),
                                ("iPad Pro 11″ (M5)", [("100%", 2420, 1668), ("60%", 1452, 1002), ("50%", 1210, 834)]),
                                ("iPad mini (A20 Pro)", [("100%", 2316, 1512), ("60%", 1390, 908), ("50%", 1158, 756)]),
                                ("iPhone Duo (Unfolded)", [("100%", 2670, 1878), ("60%", 1602, 1128), ("50%", 1336, 940)]),
                                ("iPhone 18 Pro", [("100%", 2622, 1206), ("60%", 1574, 724), ("50%", 1312, 604)]),
                                ("iPhone 18 Pro Max", [("100%", 2868, 1320), ("60%", 1720, 792), ("50%", 1434, 660)])
                            ]
                            ForEach(resolutionGroups, id: \.0) { group in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(group.0)
                                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Desk.dim)
                                    HStack(spacing: 8) {
                                        ForEach(group.1, id: \.0) { step in
                                            let isMatch = effectiveResW == step.1 && effectiveResH == step.2
                                            Button {
                                                resW = step.1
                                                resH = step.2
                                                customWidthText = "\(step.1)"
                                                customHeightText = "\(step.2)"
                                            } label: {
                                                VStack(spacing: 2) {
                                                    Text(step.0).font(.system(size: 12, weight: .bold))
                                                    Text("\(step.1)×\(step.2)").font(.system(size: 11, design: .monospaced))
                                                }
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 8)
                                                .background(isMatch ? Desk.accent : Desk.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                .foregroundStyle(isMatch ? Color.white : Desk.text)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            Divider().padding(.vertical, 2)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(L10n.text("Custom Resolution"))
                                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Desk.dim)
                                HStack(spacing: 8) {
                                    TextField("Width", text: $customWidthText)
                                        .keyboardType(.numberPad)
                                        .font(.system(size: 14, design: .monospaced))
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .background(Desk.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    Text("×").font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.dim)
                                    TextField("Height", text: $customHeightText)
                                        .keyboardType(.numberPad)
                                        .font(.system(size: 14, design: .monospaced))
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .background(Desk.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    Button(L10n.text("Apply")) {
                                        if let w = Int(customWidthText.trimmingCharacters(in: .whitespaces)),
                                           let h = Int(customHeightText.trimmingCharacters(in: .whitespaces)),
                                           w >= 640, w <= 5120, h >= 480, h <= 3200 {
                                            resW = w
                                            resH = h
                                        }
                                    }
                                    .font(.system(size: 13, weight: .semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(Desk.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .foregroundStyle(Color.white)
                                }
                            }
                            .onAppear {
                                if customWidthText.isEmpty { customWidthText = "\(effectiveResW)" }
                                if customHeightText.isEmpty { customHeightText = "\(effectiveResH)" }
                            }
                            Text(L10n.format("Active resolution: %@ × %@ (1:1 pixels).", String(effectiveResW), String(effectiveResH)))
                                .font(.system(size: 13)).foregroundStyle(Desk.dim)
                        }
                    }
                    .padding(17).deskCard()

                    Button(L10n.text("Open Window (Experimental)")) {
                        let clampedMB = min(max(Device.memoryChoicesMB.lowerBound, poolMB), Device.memoryChoicesMB.upperBound)
                        setenv("TL_MEM_MB", String(clampedMB), 1)
                        setenv("TL_MEM_GB", String(max(1, clampedMB / 1024)), 1)
                        setenv("TL_CYBERPUNK_POOL_MB", String(clampedMB), 1)
                        setenv("TL_CYBERPUNK_POOL_GB", String(max(4, min(16, (clampedMB / 4096) * 4))), 1)
                        if cpuCores > 0 { setenv("TL_CPU_CORES", String(cpuCores), 1) } else { unsetenv("TL_CPU_CORES") }
                        if gpuCores > 0 { setenv("TL_GPU_CORES", String(gpuCores), 1) } else { unsetenv("TL_GPU_CORES") }
                        HengeLog.log("macapps", "profile pool=\(GuestRAMBudget.text(clampedMB)) (\(clampedMB)MB) cpu=\(cpuCores) gpu=\(gpuCores) res=\(resAuto ? "auto" : "\(effectiveResW)x\(effectiveResH)")")
                        showScreen = true
                    }
                        .buttonStyle(DeskButtonStyle()).disabled(henge_tl_ran_program() != 0).padding(.top, 12)
                    Text(L10n.text("Only one app can run per iDream launch. Tap to left-click, scroll with one finger, drag with two fingers, and long-press to right-click; use the keyboard button to type. Swipe up to force-quit iDream when finished."))
                        .font(.system(size: 13)).foregroundStyle(Desk.dim).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
                Button(L10n.text("Delete"), role: .destructive) { confirmDelete = true }.padding(.top, 24)
            }
            .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
        }
        .background(Desk.page)
        .navigationTitle(app.name)
        .fullScreenCover(isPresented: $showScreen) { MacAppScreen(app: app) }
        .confirmationDialog(L10n.format("Delete \"%@\"?", app.name), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L10n.text("Delete"), role: .destructive) { store.delete(app); dismiss() }
        }
    }

    private func run() {
        running = true
        result = nil
        output = ""
        let exe = app.executable, out = MacAppsStore.output(for: app)
        HengeLog.log("macapps", "running \(app.name) (\(exe))")
        Task.detached(priority: .userInitiated) {
            var err = [CChar](repeating: 0, count: 512)
            let rc = henge_tl_run(exe, out.path, &err, err.count)
            let text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
            let why = String(cString: err)
            HengeLog.log("macapps", "\(exe) returned \(rc)\(why.isEmpty ? "" : ": \(why)")")
            await MainActor.run {
                output = String(text.suffix(20000))
                result = rc == -1 && !why.isEmpty ? .failed(why) : .finished(Int(rc))
                running = false
            }
        }
    }
}
