import SwiftUI
import UniformTypeIdentifiers

struct MoreRamView: View {
    @Environment(\.locale) private var interfaceLocale
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @ObservedObject private var coordinator = MoreRamCoordinator.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @State private var showJSONImporter = false
    @State private var showAnisetteEditor = false
    @State private var showAdvancedSignIn = false
    @State private var showManualAppIDs = false

    private var canNoFootprint: Bool { henge_vm_can_no_footprint() != 0 }

    var body: some View {
        let _ = interfaceLocale
        let _ = jit.attachGeneration
        NavigationStack {
            Form {
                statusSection
                autoBehaviorSection

                if case .unlockedPendingRefresh(let bundleID) = coordinator.autoState,
                   !Entitlements.increasedMemory {
                    pendingRefreshSection(bundleID: bundleID)
                }

                if let banner = coordinator.successBanner {
                    Section {
                        Label {
                            Text(L10n.text(banner)).font(.subheadline)
                        } icon: {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        }
                    }
                }

                if Entitlements.increasedMemory && !coordinator.isSignedIn {
                    DisclosureGroup(L10n.text("Advanced: Re-authenticate or Manage App IDs"), isExpanded: $showAdvancedSignIn) {
                        signInControls
                    }
                } else if !coordinator.isSignedIn {
                    signInSection
                } else {
                    teamAndAppIDsSection
                }

                if !coordinator.statusLogs.isEmpty {
                    logSection
                }
            }
            .navigationTitle(L10n.text("Max Memory & GetMoreRam"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("Close")) { dismiss() }
                }
                if coordinator.isSignedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.text("Sign Out")) {
                            coordinator.signOut(clearSavedCredentials: false)
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $showJSONImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    coordinator.importSideStoreJSON(url: first)
                } else if case .failure(let error) = result {
                    coordinator.errorMessage = error.localizedDescription
                }
            }
            .alert(L10n.text("Enter Apple 2FA Code"), isPresented: $coordinator.needsTwoFactor) {
                TextField(L10n.text("6-Digit Code"), text: $coordinator.twoFactorCode)
                    .keyboardType(.numberPad)
                Button(L10n.text("Submit")) { coordinator.submitTwoFactorCode() }
                    .disabled(coordinator.twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(L10n.text("Cancel"), role: .cancel) { coordinator.cancelTwoFactor() }
            } message: {
                Text(L10n.text("Enter the 6-digit verification code sent to your trusted Apple devices."))
            }
            .onChange(of: coordinator.needsTwoFactor) {
                coordinator.handleTwoFactorDismissedIfNeeded()
            }
            .onChange(of: coordinator.requiresManualAppIDSelection, initial: true) {
                if coordinator.requiresManualAppIDSelection {
                    showManualAppIDs = true
                }
            }
        }
    }

    private var statusSection: some View {
        Section {
            LabeledContent(L10n.text("Increased Memory Entitlement")) {
                Text(Entitlements.increasedMemory ? L10n.text("Active") : L10n.text("Not Enabled"))
                    .foregroundStyle(Entitlements.increasedMemory ? .green : .orange)
                    .fontWeight(.semibold)
            }
            LabeledContent(L10n.text("Device Physical RAM"), value: "\(Device.physicalMemoryGB) GB")
            LabeledContent(L10n.text("Launch System Quota"), value: "\(Entitlements.memoryLimitAtLaunch >> 20) MB")
            LabeledContent(L10n.text("JIT No-Footprint Bypass")) {
                Text(canNoFootprint ? L10n.text("Supported & Available") : L10n.text("Standby (active once JIT attaches)"))
                    .foregroundStyle(canNoFootprint ? .green : .secondary)
            }
        } header: {
            Text(L10n.text("iDream Memory Unlock Status"))
        } footer: {
            if Entitlements.increasedMemory {
                Text(L10n.text("This build of iDream already has Apple's increased memory entitlement—no extra setup needed. Once JIT attaches on boot, guest RAM allocates up to maximum available memory via No Footprint."))
            } else {
                Text(L10n.text("Sign in with your Apple ID below (or import a SideStore account JSON), and iDream will automatically locate your Bundle ID and enable Apple's max memory entitlement, re-checking in the background on future launches."))
            }
        }
    }

    private var autoBehaviorSection: some View {
        Section {
            Toggle(L10n.text("Auto-check & unlock max memory on launch"), isOn: $coordinator.autoEnableOnLaunch)
            if !Entitlements.increasedMemory && coordinator.dismissedHomePromptBuild != coordinator.currentBuildTag {
                Button(L10n.text("Dismiss Home Screen Reminder")) {
                    coordinator.dismissHomePromptForThisBuild()
                    dismiss()
                }
                .foregroundStyle(.secondary)
            }
        } footer: {
            Text(L10n.text("Skips network checks if max memory is already active; if reinstalled with a free certificate without refreshed entitlements, requests them from Apple automatically in the background."))
        }
    }

    private func pendingRefreshSection(bundleID: String) -> some View {
        Section(L10n.text("Final Step: Refresh Signature to Apply")) {
            Label {
                Text(L10n.format("Enabled `INCREASED_MEMORY_LIMIT` on your Apple account for %@.", String(describing: bundleID)))
                    .font(.subheadline)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            if let signer = coordinator.installedSignerApp {
                Button {
                    openURL(signer.url)
                } label: {
                    Label(L10n.format("Open %@ to Refresh Signature", String(describing: signer.name)), systemImage: "arrow.up.forward.app.fill")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            Text(L10n.text("Because Apple embeds entitlements in the provisioning profile, open your signing app, tap Refresh on iDream once, and relaunch. The status above will then show Active."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var signInSection: some View {
        Section {
            signInControls
        } header: {
            Text(L10n.text("One-Tap Auto-Unlock (Sign In Once)"))
        } footer: {
            Text(L10n.text("After signing in, iDream automatically finds and unlocks max memory for its App ID without manual selection. Credentials are stored locally in Keychain only."))
        }
    }

    @ViewBuilder
    private var signInControls: some View {
        TextField(L10n.text("Apple ID Email"), text: $coordinator.appleID)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.emailAddress)
            .disabled(coordinator.isAuthenticating)
        SecureField(L10n.text("Apple ID Password"), text: $coordinator.password)
            .disabled(coordinator.isAuthenticating)
        Toggle(L10n.text("Remember in Keychain (for auto-unlock on launch)"), isOn: $coordinator.rememberCredentials)
            .disabled(coordinator.isAuthenticating)

        DisclosureGroup(L10n.text("Advanced Anisette v3 Settings"), isExpanded: $showAnisetteEditor) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Anisette Server URL"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L10n.text("Anisette Server URL"), text: $coordinator.anisetteServerURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .disabled(coordinator.isAuthenticating)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Client Info (X-Mme-Client-Info)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L10n.text("Client Info"), text: $coordinator.anisetteClientInfo, axis: .vertical)
                    .lineLimit(1...3)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(coordinator.isAuthenticating)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("User Agent"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L10n.text("User Agent"), text: $coordinator.anisetteUserAgent, axis: .vertical)
                    .lineLimit(1...3)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(coordinator.isAuthenticating)
            }
            Button(L10n.text("Reset Anisette Cache & Restore Defaults")) {
                coordinator.anisetteServerURL = MoreRamAnisette.defaultServerURL
                coordinator.anisetteClientInfo = MoreRamAnisette.defaultClientInfo
                coordinator.anisetteUserAgent = MoreRamAnisette.defaultUserAgent
                coordinator.resetAnisetteCache()
            }
            .foregroundStyle(.secondary)
            .disabled(coordinator.isAuthenticating)
        }

        if let error = coordinator.errorMessage {
            Text(L10n.text(error))
                .font(.caption)
                .foregroundStyle(.red)
        }

        Button {
            Task { await coordinator.signIn() }
        } label: {
            HStack {
                if coordinator.isAuthenticating {
                    ProgressView().padding(.trailing, 4)
                }
                Text(coordinator.isAuthenticating ? L10n.text("Signing in & unlocking…") : L10n.text("Sign In & Unlock Max Memory"))
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(coordinator.isAuthenticating)

        Button {
            showJSONImporter = true
        } label: {
            Label(L10n.text("Import SideStore Account JSON"), systemImage: "doc.badge.plus")
        }
        .disabled(coordinator.isAuthenticating)

        if coordinator.hasStoredCredentials || coordinator.hasStoredAnisette {
            Button(L10n.text("Clear Saved Credentials & Anisette"), role: .destructive) {
                coordinator.signOut(clearSavedCredentials: true)
                coordinator.resetAnisetteCache()
            }
        }
    }

    @ViewBuilder
    private var teamAndAppIDsSection: some View {
        Section {
            if coordinator.teams.count > 1 {
                Picker(L10n.text("Developer Team"), selection: $coordinator.selectedTeamID) {
                    ForEach(coordinator.teams, id: \.identifier) { team in
                        Text("\(team.name) (\(team.identifier))").tag(team.identifier)
                    }
                }
                .disabled(coordinator.isAuthenticating || coordinator.updatingAppID != nil)
                .onChange(of: coordinator.selectedTeamID) {
                    Task { await coordinator.loadAppIDs() }
                }
            } else if let team = coordinator.selectedTeam {
                LabeledContent(L10n.text("Developer Team"), value: "\(team.name) (\(team.identifier))")
            }

            DisclosureGroup(L10n.format("Advanced: Manage All App IDs (%@)", String(describing: coordinator.appIDs.count)), isExpanded: $showManualAppIDs) {
                Toggle(L10n.text("Also request Extended Virtual Addressing (paid accounts only)"), isOn: $coordinator.includeExtendedVirtualAddressing)
                    .disabled(coordinator.isAuthenticating || coordinator.updatingAppID != nil)
                Button {
                    Task { await coordinator.loadAppIDs() }
                } label: {
                    Label(L10n.text("Refresh List"), systemImage: "arrow.clockwise")
                }
                .disabled(coordinator.isLoadingAppIDs || coordinator.isAuthenticating || coordinator.updatingAppID != nil)

                if let error = coordinator.errorMessage {
                    Text(L10n.text(error)).font(.caption).foregroundStyle(.red)
                }

                if coordinator.isLoadingAppIDs && coordinator.appIDs.isEmpty {
                    HStack {
                        ProgressView().padding(.trailing, 6)
                        Text(L10n.text("Loading…")).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(coordinator.appIDs) { item in
                        let enabled = item.isEffectivelyEnabled(unlockedBundleIDs: coordinator.unlockedBundleIDs)
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.name).font(.headline)
                                    if item.isCurrentApp {
                                        Text(L10n.text("Current App"))
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15))
                                            .foregroundStyle(Color.accentColor)
                                            .clipShape(Capsule())
                                    }
                                }
                                Text(item.bundleIdentifier)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Label(
                                    enabled ? L10n.text("Max Memory: Enabled") : L10n.text("Max Memory: Not Enabled"),
                                    systemImage: enabled ? "checkmark.circle.fill" : "exclamationmark.circle"
                                )
                                .font(.caption2)
                                .foregroundStyle(enabled ? .green : .orange)
                            }
                            Spacer()
                            if coordinator.updatingAppID == item.id {
                                ProgressView()
                            } else {
                                Button(enabled ? L10n.text("Re-apply") : L10n.text("Enable")) {
                                    Task { await coordinator.enableIncreasedMemory(for: item) }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(coordinator.updatingAppID != nil || coordinator.isLoadingAppIDs || coordinator.isAuthenticating)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private var logSection: some View {
        Section(L10n.text("Activity Log")) {
            ForEach(Array(coordinator.statusLogs.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
