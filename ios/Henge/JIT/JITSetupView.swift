// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// The JIT walkthrough: pick a way in, follow its numbered steps, end with JIT on.
///
/// Three ways in. Pairing on this iPhone (iOS 27) and a pairing file made on a
/// computer both lead to Built-in StikJIT and share the last two steps,
/// LocalDevVPN and enabling. StikDebug has its own short page. Presented from
/// onboarding, Settings › JIT, and whenever Start finds JIT not set up.
struct JITSetupFlow: View {
    @Environment(\.locale) private var interfaceLocale
    enum Step: Hashable { case pairOnDevice, importFile, connect, enable, stikDebug, trollStore, jailbreak }

    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var pairing = OnDevicePairing.shared
    @State private var path: [Step] = []
    @State private var importing = false
    @Environment(\.dismiss) private var dismiss

    private var device: String { OnDevicePairing.deviceKind }

    var body: some View {
        let _ = interfaceLocale
        NavigationStack(path: $path) {
            choose
                .hengeDestination(for: Step.self) { step in
                    switch step {
                    case .pairOnDevice: pairOnDevice
                    case .importFile: importFile
                    case .connect: connect
                    case .enable: enable
                    case .stikDebug: stikDebug
                    case .trollStore: trollStore
                    case .jailbreak: jailbreak
                    }
                }
        }
        .tint(Theme.accent)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .data]) { result in
            switch result {
            case .success(let url): jit.importPairingFile(url)
            case .failure(let failure):
                HengeLog.log("jit", "pairing import failed: \(failure.localizedDescription)")
            }
        }
        .onAppear {
            jit.refreshPairingStatus()
            pairing.reset()
            // A failed enable from the Library lands on the step that can fix it.
            if jit.error != nil, jit.hasPairing, jit.resolvedMethod == .builtIn {
                path = [.enable]
            }
            HengeLog.log("ui", "JIT walkthrough opened")
        }
        // Swiping the sheet away, or a copy shown from onboarding, must not
        // leave a request to show it again behind.
        .onDisappear { jit.showSetup = false }
    }

    private func close() {
        jit.showSetup = false
        dismiss()
    }

    // MARK: Choose

    private var choose: some View {
        page(symbol: "bolt.fill", title: L10n.text("Enable JIT Acceleration"),
             subtitle: L10n.format("macOS requires dynamic code execution permissions, which on iOS must be granted by attaching a debugger. Choose how to enable JIT on this %@.", String(describing: device))) {
            VStack(spacing: 10) {
                let builtIn = HengeBuiltInJIT.unavailableReason
                way(L10n.format("Pair Directly on This %@", String(describing: device)), symbol: "iphone.radiowaves.left.and.right",
                    detail: builtIn ?? (!OnDevicePairing.isSupported ? L10n.text("Requires iOS / iPadOS 27 or later.")
                        : jit.pairingSource == .onDevice ? L10n.format("Paired on this %@.", String(describing: device))
                        : L10n.text("Computer-free local pairing via Settings in ~1 minute.")),
                    done: jit.pairingSource == .onDevice,
                    enabled: builtIn == nil && OnDevicePairing.isSupported) { path.append(.pairOnDevice) }
                way(L10n.text("Use Pairing File (RPPairing)"), symbol: "doc.badge.plus",
                    detail: builtIn ?? (jit.pairingSource == .imported ? L10n.text("Pairing file imported.")
                        : L10n.text("Import a device pairing file generated on a computer.")),
                    done: jit.pairingSource == .imported,
                    enabled: builtIn == nil) { path.append(.importFile) }
                way(L10n.text("Use StikDebug"), symbol: "ant",
                    detail: JITBootstrap.isStikDebugInstalled ? L10n.text("StikDebug is installed.")
                        : L10n.text("Enable JIT via the StikDebug app."),
                    done: jit.method == .stikDebug) { path.append(.stikDebug) }
                way(L10n.text("Use TrollStore"), symbol: "sparkles",
                    detail: JITBootstrap.isTrollStoreInstalled ? L10n.text("TrollStore is installed.")
                        : L10n.text("For devices where iDream was installed via TrollStore."),
                    done: jit.method == .trollStore) { path.append(.trollStore) }
                way(L10n.text("Use Jailbreak (Dopamine)"), symbol: "lock.open",
                    detail: JITBootstrap.debuggedAtLaunch ? L10n.text("JIT was already active at launch.")
                        : JITBootstrap.isJailbroken ? L10n.text("Jailbreak detected—enable \"Allow JIT in Apps\" in Dopamine settings.")
                        : L10n.text("Dopamine enables JIT for all apps with a single toggle."),
                    done: jit.method == .jailbreak || JITBootstrap.debuggedAtLaunch) { path.append(.jailbreak) }
            }
            if jit.hasPairing && HengeBuiltInJIT.isAvailable {
                Button { path.append(.connect) } label: {
                    Label(L10n.text("Continue with Current Pairing"), systemImage: "arrow.right")
                        .font(.system(size: 14, weight: .semibold))
                }
                .padding(.top, 4)
            }
        } actions: {
            Button(L10n.text("Later")) { close() }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textDim)
        }
    }

    private func way(_ title: String, symbol: String, detail: String, done: Bool,
                     enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34, height: 34)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text(title)).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(L10n.text(detail)).font(.system(size: 13)).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: done ? "checkmark.circle.fill" : "chevron.right")
                    .font(.system(size: done ? 18 : 13, weight: .semibold))
                    .foregroundStyle(done ? .green : Theme.textDim.opacity(0.7))
            }
            .padding(14)
            .contentShape(Rectangle())
            .hengeCard()
        }
        .buttonStyle(CardButtonStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }

    // MARK: Pair on this device

    private var pairedOnDevice: Bool {
        if case .paired = pairing.phase { return true }
        return false
    }

    private var pairOnDevice: some View {
        page(symbol: "iphone.radiowaves.left.and.right", title: L10n.format("Pair on This %@", String(describing: device)),
             subtitle: L10n.format("iDream simulates a computer on the local network so your %@ can pair with it just like a Mac.", String(describing: device))) {
            VStack(alignment: .leading, spacing: 14) {
                point(1, L10n.text("Turn on Wi-Fi, tap **Start Pairing** below, and allow Local Network access."),
                      done: pairing.phase != .idle)
                point(2, L10n.format("Go to **Settings › Privacy & Security › Developer Mode**, scroll to the bottom, and tap **Pair with %@**.", String(describing: OnDevicePairing.hostName)),
                      done: pairing.isShowingPin || pairedOnDevice)
                point(3, L10n.text("Enter the pairing code shown by iDream (also delivered via notification banner so you don't need to switch apps)."),
                      done: pairedOnDevice)
                point(4, L10n.text("Return to iDream."), done: pairedOnDevice)
            }
            .padding(16).hengeCard()
            pairingStatus
        } actions: {
            switch pairing.phase {
            case .idle, .failed:
                Button { pairing.start() } label: {
                    Label(L10n.text("Start Pairing"), systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(PrimaryButtonStyle())
            case .waiting, .pin:
                Button(L10n.text("Cancel Pairing"), role: .cancel) { pairing.cancel() }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.textDim)
            case .paired:
                Button(L10n.text("Continue")) { path.append(.connect) }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    @ViewBuilder private var pairingStatus: some View {
        switch pairing.phase {
        case .idle:
            EmptyView()
        case .waiting:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.accent)
                    Text(L10n.format("Waiting for %@…", String(describing: device))).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
                Button(L10n.text("Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .font(.system(size: 14, weight: .semibold))
                if pairing.backgroundLimited {
                    Text(L10n.text("Your current installation method limits background waiting to ~30 seconds. Switch to Settings immediately to pair."))
                        .font(.system(size: 13)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).hengeCard()
        case .pin(let pin):
            VStack(spacing: 8) {
                Text(L10n.format("Enter this pairing code on your %@", String(describing: device))).font(.system(size: 14))
                    .foregroundStyle(Theme.textDim)
                Text(pin).font(.system(size: 40, weight: .bold, design: .monospaced)).tracking(6)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .accessibilityLabel(L10n.format("Pairing code %@", String(describing: pin.map(String.init).joined(separator: " "))))
            }
            .frame(maxWidth: .infinity)
            .padding(18).hengeCard(high: true)
        case .paired(let name):
            outcome(L10n.format("Paired with \"%@\"", String(describing: name)), ok: true)
        case .failed(let message):
            outcome(message, ok: false)
        }
    }

    // MARK: Import a pairing file

    private var importFile: some View {
        page(symbol: "doc.badge.plus", title: L10n.text("Import Pairing File"),
             subtitle: L10n.format("Generate a pairing file for this %@ on a computer and import it so iDream can connect.", String(describing: device))) {
            VStack(alignment: .leading, spacing: 14) {
                point(1, L10n.format("Follow the [StikDebug Pairing Guide](https://github.com/StikDebug/StikDebug-Guide/blob/main/pairing_file.md) on a computer to create a pairing file for this %@.", String(describing: device)),
                      done: jit.pairingSource == .imported)
                point(2, L10n.format("Save it to Files or AirDrop it to this %@.", String(describing: device)),
                      done: jit.pairingSource == .imported)
                point(3, L10n.text("Tap **Select Pairing File** and choose the file."), done: jit.pairingSource == .imported)
            }
            .padding(16).hengeCard()
            Label(L10n.text("The pairing file is stored exclusively inside the app's Documents folder for the built-in JIT helper."),
                  systemImage: "lock.fill")
                .font(.system(size: 13)).foregroundStyle(Theme.textDim)
            if let error = jit.error { outcome(error, ok: false) }
        } actions: {
            if jit.pairingSource == .imported {
                Button(L10n.text("Continue")) { path.append(.connect) }.buttonStyle(PrimaryButtonStyle())
                Button(L10n.text("Choose Another File")) { importing = true }
                    .font(.system(size: 15, weight: .medium))
            } else {
                Button { importing = true } label: { Label(L10n.text("Select Pairing File"), systemImage: "folder") }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    // MARK: LocalDevVPN

    private var connect: some View {
        page(symbol: "network.badge.shield.half.filled", title: L10n.text("Connect LocalDevVPN"),
             subtitle: L10n.format("iDream connects to this %@'s debug service via a local loopback VPN (traffic never leaves your device).", String(describing: device))) {
            VStack(alignment: .leading, spacing: 14) {
                point(1, L10n.format("Install [LocalDevVPN](%@) from the App Store.", String(describing: LocalDevVPN.appStore.absoluteString)),
                      done: LocalDevVPN.isInstalled)
                point(2, L10n.text("Tap **Connect LocalDevVPN**; it will automatically return to iDream once connected."))
                point(3, L10n.text("Keep LocalDevVPN connected until JIT is enabled."))
            }
            .padding(16).hengeCard()
        } actions: {
            Button(L10n.text(LocalDevVPN.actionTitle)) { LocalDevVPN.open() }
                .buttonStyle(PrimaryButtonStyle())
            Button(L10n.text("Connected, Continue")) { path.append(.enable) }
                .font(.system(size: 15, weight: .medium))
        }
    }

    // MARK: Enable

    private var attached: Bool { jit.attachGeneration > 0 || JITBootstrap.debuggedFlag }

    private var enable: some View {
        page(symbol: "bolt.badge.checkmark", title: L10n.text("Enable JIT"),
             subtitle: L10n.text("First-time setup downloads and mounts Apple's Developer Disk Image, which may take about 1 minute.")) {
            VStack(alignment: .leading, spacing: 14) {
                point(1, L10n.text("Tap **Check Environment** to verify LocalDevVPN and the Developer Disk Image."),
                      done: jit.prepared || attached)
                point(2, L10n.text("Tap **Enable JIT**; once the helper attaches, you can start your Mac."), done: attached)
            }
            .padding(16).hengeCard()

            if jit.busy {
                HStack(spacing: 11) {
                    ProgressView().tint(Theme.accent)
                    Text(L10n.text(jit.status ?? L10n.text("Working…"))).font(.system(size: 14)).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                }
                .padding(16).hengeCard(high: true)
            } else if attached {
                outcome(L10n.text("JIT is enabled. You can now start your Mac."), ok: true)
            } else if let error = jit.error {
                VStack(alignment: .leading, spacing: 10) {
                    outcome(error, ok: false)
                    if jit.advice?.actions.contains(.pairAgain) == true {
                        Button(OnDevicePairing.isSupported ? L10n.text("Pair Again") : L10n.text("Re-import Pairing File")) {
                            path = [OnDevicePairing.isSupported ? .pairOnDevice : .importFile]
                        }
                        .font(.system(size: 14, weight: .semibold))
                    }
                    if jit.advice?.actions.contains(.connectLocalDevVPN) == true {
                        Button(L10n.text(LocalDevVPN.actionTitle)) { LocalDevVPN.open() }
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
            } else if let status = jit.status {
                outcome(status, ok: true)
            }

            if !attached {
                Button(L10n.text("Reset Developer Disk Image (DDI)"), role: .destructive) { jit.resetDDI() }
                    .font(.system(size: 13, weight: .medium))
                    .disabled(jit.busy)
                    .padding(.top, 4)
            }
        } actions: {
            if attached {
                Button(L10n.text("Done")) { close() }.buttonStyle(PrimaryButtonStyle())
            } else if jit.prepared {
                Button { jit.enableBuiltIn() } label: { Label(L10n.text("Enable JIT"), systemImage: "bolt.fill") }
                    .buttonStyle(PrimaryButtonStyle(enabled: !jit.busy))
                    .disabled(jit.busy)
            } else {
                Button(L10n.text("Check Environment")) { jit.prepareBuiltIn() }
                    .buttonStyle(PrimaryButtonStyle(enabled: !jit.busy))
                    .disabled(jit.busy)
            }
        }
    }

    // MARK: StikDebug

    private var stikDebug: some View {
        page(symbol: "ant", title: L10n.text("Use StikDebug"),
             subtitle: L10n.text("StikDebug acts as an external debugger to grant JIT to iDream automatically.")) {
            VStack(alignment: .leading, spacing: 14) {
                point(1, L10n.text("Install [StikDebug](https://github.com/StikDebug/StikDebug/releases/latest)."),
                      done: JITBootstrap.isStikDebugInstalled)
                point(2, L10n.format("Import this %@'s pairing file into StikDebug.", String(describing: device)))
                point(3, L10n.format("Install and connect [LocalDevVPN](%@).", String(describing: LocalDevVPN.appStore.absoluteString)))
                point(4, L10n.text("When booting a Mac, iDream will jump to StikDebug to attach and return automatically."))
            }
            .padding(16).hengeCard()
        } actions: {
            Button(L10n.text("Use StikDebug")) {
                jit.method = .stikDebug
                HengeLog.log("ui", "JIT method set to StikDebug")
                close()
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    // MARK: TrollStore

    private var trollStore: some View {
        page(symbol: "sparkles", title: L10n.text("Use TrollStore"),
             subtitle: L10n.text("Apps installed via TrollStore can enable JIT directly without pairing files or a VPN.")) {
            VStack(alignment: .leading, spacing: 14) {
                point(1, L10n.text("Install the iDream IPA via TrollStore on a supported iOS / iPadOS version."),
                      done: JITBootstrap.isInstalledWithTrollStore)
                point(2, L10n.text("Enable \"URL Scheme\" inside TrollStore Settings."))
                point(3, L10n.text("When booting a Mac, iDream will briefly invoke TrollStore to attach JIT."))
            }
            .padding(16).hengeCard()
            if !JITBootstrap.isTrollStoreInstalled {
                Label(L10n.format("TrollStore was not found on this %@ (supports iOS 14.0 to 17.0 only).", String(describing: device)), systemImage: "info.circle")
                    .font(.system(size: 13)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            Button(L10n.text("Use TrollStore")) {
                jit.method = .trollStore
                HengeLog.log("ui", "JIT method set to TrollStore")
                close()
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    // MARK: Jailbreak

    private var jailbreak: some View {
        page(symbol: "lock.open", title: L10n.text("Use Jailbreak"),
             subtitle: L10n.text("Enabling \"Allow JIT in Apps\" in Dopamine grants JIT automatically whenever the app launches.")) {
            VStack(alignment: .leading, spacing: 14) {
                point(1, L10n.text("Open Dopamine and go to Settings."), done: JITBootstrap.isJailbroken)
                point(2, L10n.text("Enable \"Allow JIT in Apps\"."))
                point(3, L10n.text("Force quit iDream and reopen it (applies at launch)."),
                      done: JITBootstrap.debuggedAtLaunch)
            }
            .padding(16).hengeCard()
            if JITBootstrap.debuggedAtLaunch {
                Label(L10n.text("iDream launched with debug flags active; JIT is ready."), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13)).foregroundStyle(.green)
            } else if !JITBootstrap.isJailbroken {
                Label(L10n.format("No jailbreak environment detected on this %@.", String(describing: device)), systemImage: "info.circle")
                    .font(.system(size: 13)).foregroundStyle(Theme.textDim)
            }
        } actions: {
            Button(L10n.text("Use Jailbreak Mode")) {
                jit.method = .jailbreak
                HengeLog.log("ui", "JIT method set to jailbreak")
                close()
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    // MARK: Pieces

    private func page<Content: View, Actions: View>(
        symbol: String, title: String, subtitle: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions) -> some View {
        ZStack {
            Theme.backdrop
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: symbol)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 56, height: 56)
                        .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Text(L10n.text(title)).font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(L10n.text(subtitle)).font(.system(size: 15)).foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    content()
                }
                .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 24)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) { actions() }
                .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 16)
                .background(Theme.backdrop)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("Close")) { close() }
            }
        }
    }

    private func point(_ number: Int, _ text: String, done: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green.opacity(0.18) : Theme.accentSoft)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.green)
                } else {
                    Text("\(number)").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accent)
                }
            }
            .frame(width: 26, height: 26)
            Text(.init(L10n.text(text)))
                .font(.system(size: 15))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func outcome(_ text: String, ok: Bool) -> some View {
        Label(L10n.text(text), systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(ok ? .green : .red)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).hengeCard()
    }
}
