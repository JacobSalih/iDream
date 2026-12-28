import CryptoKit
import Foundation
import Security
import StosSign_API
import StosSign_Common
import SwiftUI
import UIKit

enum MoreRamError: LocalizedError {
    case invalidServerURL
    case missingCredentials
    case missingProvisioningURLs
    case invalidServerResponse(String)
    case missingADIData
    case provisioningFailed(String)
    case notSignedIn
    case noTeamsFound
    case invalidSideStoreFile(String)
    case randomGenerationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Invalid Anisette server URL."
        case .missingCredentials:
            return "Enter your Apple ID and password."
        case .missingProvisioningURLs:
            return "Could not fetch Anisette provisioning URLs from Apple. Please try again later."
        case .invalidServerResponse(let detail):
            return "Invalid server response: \(detail)"
        case .missingADIData:
            return "Anisette headers are missing required fields."
        case .provisioningFailed(let reason):
            return "Anisette device provisioning failed: \(reason)"
        case .notSignedIn:
            return "Sign in with your Apple ID and select a developer team first."
        case .noTeamsFound:
            return "No eligible developer teams found for this Apple ID."
        case .invalidSideStoreFile(let detail):
            return "Invalid SideStore account file format: \(detail)"
        case .randomGenerationFailed(let status):
            return "Could not generate a secure device identifier (OSStatus \(status))."
        }
    }
}

final class MoreRamKeychain {
    static let shared = MoreRamKeychain()

    private let service = "com.henge.ipac.moreram"

    private init() {}

    var appleIDEmail: String? {
        get { string(for: "appleIDEmailAddress") }
        set { set(newValue, for: "appleIDEmailAddress") }
    }

    var appleIDPassword: String? {
        get { string(for: "appleIDPassword") }
        set { set(newValue, for: "appleIDPassword") }
    }

    var identifier: String? {
        get { string(for: "identifier") }
        set { set(newValue, for: "identifier") }
    }

    var adiPb: String? {
        get { string(for: "adiPb") }
        set { set(newValue, for: "adiPb") }
    }

    func clearCredentials() {
        appleIDEmail = nil
        appleIDPassword = nil
    }

    func clearAnisette() {
        identifier = nil
        adiPb = nil
    }

    private func data(for key: String) -> Data? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private func string(for key: String) -> String? {
        guard let data = data(for: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func set(_ string: String?, for key: String) {
        set(string?.data(using: .utf8), for: key)
    }

    private func set(_ data: Data?, for key: String) {
        SecItemDelete(baseQuery(for: key) as CFDictionary)
        guard let data else { return }
        var attrs = baseQuery(for: key)
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attrs[kSecValueData as String] = data
        SecItemAdd(attrs as CFDictionary, nil)
    }

    private func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}

@MainActor
final class MoreRamAnisette {
    nonisolated static let defaultServerURL = MoreRamGrandSlam.servers[0]
    nonisolated static let defaultClientInfo = "<MacBookPro18,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    nonisolated static let defaultUserAgent = "AuthKit/1 (Macintosh; OS X 26.6) (com.apple.akd/1.0)"

    private let baseURL: URL
    private let clientInfo: String
    private let userAgent: String
    private let operationIsCurrent: () -> Bool
    private let logHandler: (String) -> Void

    init(
        serverURL: URL,
        clientInfo: String = MoreRamAnisette.defaultClientInfo,
        userAgent: String = MoreRamAnisette.defaultUserAgent,
        operationIsCurrent: @escaping () -> Bool,
        logHandler: @escaping (String) -> Void
    ) {
        self.baseURL = Self.normalizeBaseURL(serverURL)
        let trimmedClient = clientInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAgent = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        self.clientInfo = MoreRamGrandSlam.acceptedClientInfo(trimmedClient.isEmpty ? Self.defaultClientInfo : trimmedClient)
        self.userAgent = trimmedAgent.isEmpty ? Self.defaultUserAgent : trimmedAgent
        self.operationIsCurrent = operationIsCurrent
        self.logHandler = logHandler
    }

    var host: String { baseURL.host ?? baseURL.absoluteString }

    nonisolated static func normalizeBaseURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix("/v3") {
            path.removeLast(3)
            while path.hasSuffix("/") { path.removeLast() }
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url ?? url
    }

    func getAnisetteData() async throws -> AnisetteData {
        try checkOperation()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let urlSession = URLSession(configuration: config)
        defer { urlSession.finishTasksAndInvalidate() }

        if let identifier = MoreRamKeychain.shared.identifier,
           let adiPb = MoreRamKeychain.shared.adiPb,
           let decoded = Data(base64Encoded: identifier),
           decoded.count == 16,
           !adiPb.isEmpty {
            return try await fetchV3Headers(
                identifier: identifier,
                adiPb: adiPb,
                allowReprovision: true,
                session: urlSession
            )
        }
        return try await provisionAndFetch(session: urlSession)
    }

    private func checkOperation() throws {
        try Task.checkCancellation()
        guard operationIsCurrent() else { throw CancellationError() }
    }

    private func ensureClientIdentity() throws -> (identifier: String, mdLu: String, deviceId: String) {
        try checkOperation()
        let identifier: String
        if let stored = MoreRamKeychain.shared.identifier,
           let decoded = Data(base64Encoded: stored),
           decoded.count == 16 {
            identifier = stored
        } else {
            var bytes = [UInt8](repeating: 0, count: 16)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else {
                throw MoreRamError.randomGenerationFailed(status)
            }
            identifier = Data(bytes).base64EncodedString()
            MoreRamKeychain.shared.identifier = identifier
        }

        guard let decoded = Data(base64Encoded: identifier), decoded.count == 16 else {
            throw MoreRamError.missingADIData
        }
        let b = [UInt8](decoded)
        let uuid = UUID(uuid: (
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
        ))
        let mdLu = SHA256.hash(data: decoded).map { String(format: "%02hhX", $0) }.joined()
        return (identifier, mdLu, uuid.uuidString.uppercased())
    }

    private func provisionAndFetch(session: URLSession) async throws -> AnisetteData {
        try checkOperation()
        let identity = try ensureClientIdentity()
        logHandler("Querying Apple for Anisette provisioning URLs…")

        var lookupRequest = buildAppleRequest(
            url: URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!,
            mdLu: identity.mdLu,
            deviceId: identity.deviceId
        )
        lookupRequest.httpMethod = "GET"

        let (lookupData, _) = try await session.data(for: lookupRequest)
        try checkOperation()
        guard let plist = try? PropertyListSerialization.propertyList(from: lookupData, format: nil) as? [String: [String: Any]],
              let startStr = plist["urls"]?["midStartProvisioning"] as? String,
              let startURL = URL(string: startStr),
              let endStr = plist["urls"]?["midFinishProvisioning"] as? String,
              let endURL = URL(string: endStr) else {
            throw MoreRamError.missingProvisioningURLs
        }

        logHandler("Provisioning device via Anisette v3 WebSocket…")
        let endpoint = webSocketURL(from: baseURL.appendingPathComponent("v3").appendingPathComponent("provisioning_session"))
        var wsRequest = URLRequest(url: endpoint)
        wsRequest.timeoutInterval = 12
        let socket = session.webSocketTask(with: wsRequest)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        for _ in 0..<20 {
            let message = try await socket.receive()
            try checkOperation()
            guard case .string(let text) = message else {
                throw MoreRamError.provisioningFailed("Server returned a non-text WebSocket frame.")
            }
            guard let raw = text.data(using: .utf8),
                  let json = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  let result = json["result"] as? String else {
                throw MoreRamError.provisioningFailed("Could not parse server JSON.")
            }

            switch result {
            case "GiveIdentifier":
                try await sendJSON(["identifier": identity.identifier], on: socket)
            case "GiveStartProvisioningData":
                let spim = try await fetchStartProvisioning(url: startURL, identity: identity, session: session)
                try await sendJSON(["spim": spim], on: socket)
            case "GiveEndProvisioningData":
                guard let cpim = json["cpim"] as? String else {
                    throw MoreRamError.provisioningFailed("Server did not provide the cpim parameter.")
                }
                let endData = try await fetchEndProvisioning(url: endURL, cpim: cpim, identity: identity, session: session)
                try await sendJSON(endData, on: socket)
            case "ProvisioningSuccess":
                guard let adiPb = json["adi_pb"] as? String, !adiPb.isEmpty else {
                    throw MoreRamError.provisioningFailed("Server did not return adi_pb data.")
                }
                MoreRamKeychain.shared.adiPb = adiPb
                logHandler("Anisette device provisioning complete.")
                return try await fetchV3Headers(
                    identifier: identity.identifier,
                    adiPb: adiPb,
                    allowReprovision: false,
                    session: session
                )
            default:
                if result.contains("Error") || result.contains("Invalid") || result == "ClosingPerRequest" || result == "Timeout" || result == "TextOnly" {
                    let detail = Self.stringField("message", in: json).map { " (\($0))" } ?? ""
                    throw MoreRamError.provisioningFailed("\(result)\(detail)")
                }
            }
        }
        throw MoreRamError.provisioningFailed("Anisette provisioning timed out.")
    }

    private func fetchStartProvisioning(url: URL, identity: (identifier: String, mdLu: String, deviceId: String), session: URLSession) async throws -> String {
        try checkOperation()
        let body: [String: Any] = ["Header": [String: Any](), "Request": [String: Any]()]
        var request = buildAppleRequest(url: url, mdLu: identity.mdLu, deviceId: identity.deviceId)
        request.httpMethod = "POST"
        request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        let (data, _) = try await session.data(for: request)
        try checkOperation()
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]],
              let spim = plist["Response"]?["spim"] as? String else {
            throw MoreRamError.invalidServerResponse("Apple did not return valid start provisioning data.")
        }
        return spim
    }

    private func fetchEndProvisioning(url: URL, cpim: String, identity: (identifier: String, mdLu: String, deviceId: String), session: URLSession) async throws -> [String: String] {
        try checkOperation()
        let body: [String: Any] = ["Header": [String: Any](), "Request": ["cpim": cpim]]
        var request = buildAppleRequest(url: url, mdLu: identity.mdLu, deviceId: identity.deviceId)
        request.httpMethod = "POST"
        request.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        let (data, _) = try await session.data(for: request)
        try checkOperation()
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]],
              let ptm = plist["Response"]?["ptm"] as? String,
              let tk = plist["Response"]?["tk"] as? String else {
            throw MoreRamError.invalidServerResponse("Apple did not return valid end provisioning data.")
        }
        return ["ptm": ptm, "tk": tk]
    }

    private func fetchV3Headers(identifier: String, adiPb: String, allowReprovision: Bool, session: URLSession) async throws -> AnisetteData {
        try checkOperation()
        let identity = try ensureClientIdentity()
        logHandler("Fetching Anisette v3 headers from \(baseURL.host ?? baseURL.absoluteString)…")

        var request = URLRequest(url: baseURL.appendingPathComponent("v3").appendingPathComponent("get_headers"))
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "identifier": identifier,
            "adi_pb": adiPb
        ])

        let (data, response) = try await session.data(for: request)
        try checkOperation()
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw MoreRamError.invalidServerResponse("Anisette returned a non-JSON response (HTTP \(statusCode)).")
        }

        if Self.stringField("result", in: json) == "GetHeadersError" {
            let message = Self.stringField("message", in: json) ?? "Unknown error"
            if allowReprovision && message.contains("-45061") {
                logHandler("Anisette credentials require reprovisioning (-45061), re-registering automatically…")
                MoreRamKeychain.shared.adiPb = nil
                return try await provisionAndFetch(session: session)
            }
            throw MoreRamError.invalidServerResponse(message)
        }

        guard let machineID = Self.stringField("X-Apple-I-MD-M", in: json),
              let oneTimePassword = Self.stringField("X-Apple-I-MD", in: json),
              let rinfoStr = Self.stringField("X-Apple-I-MD-RINFO", in: json),
              let routingInfo = UInt64(rinfoStr) else {
            throw MoreRamError.missingADIData
        }

        return AnisetteData(
            machineID: machineID,
            oneTimePassword: oneTimePassword,
            localUserID: identity.mdLu,
            routingInfo: routingInfo,
            deviceUniqueIdentifier: identity.deviceId,
            deviceSerialNumber: "0",
            deviceDescription: clientInfo,
            date: Date(),
            locale: Locale.current,
            timeZone: TimeZone.current
        )
    }

    private static func stringField(_ key: String, in dict: [String: Any]) -> String? {
        guard let value = dict[key] else { return nil }
        if let str = value as? String { return str }
        if let num = value as? NSNumber { return num.stringValue }
        return nil
    }

    private func sendJSON(_ dictionary: [String: String], on socket: URLSessionWebSocketTask) async throws {
        try checkOperation()
        let data = try JSONSerialization.data(withJSONObject: dictionary)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await socket.send(.string(text))
        try checkOperation()
    }

    private func webSocketURL(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        if components.scheme == "https" {
            components.scheme = "wss"
        } else if components.scheme == "http" {
            components.scheme = "ws"
        }
        return components.url ?? url
    }

    private func buildAppleRequest(url: URL, mdLu: String, deviceId: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(clientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(mdLu, forHTTPHeaderField: "X-Apple-I-MD-LU")
        request.setValue(deviceId, forHTTPHeaderField: "X-Mme-Device-Id")

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        request.setValue(formatter.string(from: Date()), forHTTPHeaderField: "X-Apple-I-Client-Time")
        request.setValue(Locale.current.identifier, forHTTPHeaderField: "X-Apple-Locale")
        request.setValue(TimeZone.current.abbreviation() ?? "GMT", forHTTPHeaderField: "X-Apple-I-TimeZone")
        return request
    }
}

struct MoreRamSideStoreAccount: Decodable {
    let email: String
    let password: String
    let adiPB: String
    let localUser: String

    enum CodingKeys: String, CodingKey {
        case email
        case password
        case adiPB
        case adiPb
        case adipb
        case adiSnake = "adi_pb"
        case localUser = "local_user"
        case localuser
        case localUserCamel = "localUser"
        case identifier
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
        password = try container.decodeIfPresent(String.self, forKey: .password) ?? ""
        adiPB = try container.decodeIfPresent(String.self, forKey: .adiPB)
            ?? container.decodeIfPresent(String.self, forKey: .adiPb)
            ?? container.decodeIfPresent(String.self, forKey: .adipb)
            ?? container.decodeIfPresent(String.self, forKey: .adiSnake)
            ?? ""
        localUser = try container.decodeIfPresent(String.self, forKey: .localUser)
            ?? container.decodeIfPresent(String.self, forKey: .localuser)
            ?? container.decodeIfPresent(String.self, forKey: .localUserCamel)
            ?? container.decodeIfPresent(String.self, forKey: .identifier)
            ?? ""
    }

    static func importAndStore(from data: Data) throws -> MoreRamSideStoreAccount {
        let parsed = try JSONDecoder().decode(MoreRamSideStoreAccount.self, from: data)
        let email = parsed.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = parsed.password.trimmingCharacters(in: .whitespacesAndNewlines)
        let adiPB = parsed.adiPB.trimmingCharacters(in: .whitespacesAndNewlines)
        let localUser = parsed.localUser.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !email.isEmpty else { throw MoreRamError.invalidSideStoreFile("Missing email field.") }
        guard !password.isEmpty else { throw MoreRamError.invalidSideStoreFile("Missing password field.") }
        guard !adiPB.isEmpty else { throw MoreRamError.invalidSideStoreFile("Missing adiPB field.") }
        guard let decoded = Data(base64Encoded: localUser), decoded.count == 16 else {
            throw MoreRamError.invalidSideStoreFile("local_user must be a 16-byte Base64 string.")
        }

        MoreRamKeychain.shared.appleIDEmail = email
        MoreRamKeychain.shared.appleIDPassword = password
        MoreRamKeychain.shared.adiPb = adiPB
        MoreRamKeychain.shared.identifier = localUser
        return parsed
    }
}

struct MoreRamAppIDItem: Identifiable {
    var appID: AppID
    var didJustUnlock = false

    var id: String { appID.identifier }
    var name: String { appID.name }
    var bundleIdentifier: String { appID.bundleIdentifier }
    var expirationDate: Date? { appID.expirationDate }

    var isCurrentApp: Bool {
        MoreRamAppIDSelection.matchesCurrentApp(
            bundleIdentifier,
            currentBundleIdentifier: Bundle.main.bundleIdentifier ?? ""
        )
    }

    var isLikelyHengeOrIPac: Bool {
        let lower = bundleIdentifier.lowercased()
        return isCurrentApp || lower.contains("idream") || lower.contains("henge") || lower.contains("ipac")
    }

    var hasIncreasedMemoryLimit: Bool {
        didJustUnlock
            || (isCurrentApp && Entitlements.increasedMemory)
            || Self.featureEnabled("INCREASED_MEMORY_LIMIT", in: appID.features)
    }

    func isEffectivelyEnabled(unlockedBundleIDs: Set<String>) -> Bool {
        hasIncreasedMemoryLimit || unlockedBundleIDs.contains(bundleIdentifier.lowercased())
    }

    private static func featureEnabled(_ key: String, in features: [String: Any]) -> Bool {
        guard let value = features[key] else { return false }
        if let boolVal = value as? Bool { return boolVal }
        if let numVal = value as? NSNumber { return numVal.boolValue }
        if let strVal = value as? String { return strVal.lowercased() == "true" || strVal == "1" }
        return true
    }
}

@MainActor
final class MoreRamCoordinator: ObservableObject {
    enum AutoUnlockState: Equatable {
        case idle
        case alreadyActive
        case checking
        case unlockedPendingRefresh(String)
        case needsSetup
        case needsTwoFactor
        case failed(String)
    }

    static let shared = MoreRamCoordinator()

    private static let unlockedBundleIDsKey = "ipac.moreram.unlockedBundleIDs"

    @AppStorage("ipac.anisetteURL") var anisetteServerURL = MoreRamAnisette.defaultServerURL
    @AppStorage("ipac.anisetteClientInfo") var anisetteClientInfo = MoreRamAnisette.defaultClientInfo
    @AppStorage("ipac.anisetteUserAgent") var anisetteUserAgent = MoreRamAnisette.defaultUserAgent
    @AppStorage("ipac.moreram.autoOnLaunch") var autoEnableOnLaunch = true
    @AppStorage("ipac.moreram.dismissedHomePromptBuild") var dismissedHomePromptBuild = ""

    @Published var showSheet = false
    @Published var autoState: AutoUnlockState = Entitlements.increasedMemory ? .alreadyActive : .idle

    @Published var appleID = MoreRamKeychain.shared.appleIDEmail ?? ""
    @Published var password = MoreRamKeychain.shared.appleIDPassword ?? ""
    @Published var rememberCredentials = true
    @Published var includeExtendedVirtualAddressing = false

    @Published var isAuthenticating = false
    @Published var isLoadingAppIDs = false
    @Published var updatingAppID: String?
    @Published var needsTwoFactor = false
    @Published var twoFactorCode = ""
    @Published var isSubmittingTwoFactor = false

    @Published var teams: [Team] = []
    @Published var selectedTeamID: String = "" {
        didSet {
            guard oldValue != selectedTeamID else { return }
            operationState.invalidate(.appIDs)
            isLoadingAppIDs = false
            appIDs = []
            appIDsTeamID = nil
        }
    }
    @Published var appIDs: [MoreRamAppIDItem] = []
    @Published var requiresManualAppIDSelection = false

    @Published var statusLogs: [String] = []
    @Published var errorMessage: String?
    @Published var successBanner: String?

    @Published private(set) var unlockedBundleIDs: Set<String>

    private var account: Account?
    private var session: AppleAPISession?
    private var operationState = MoreRamOperationState()
    private var appIDsTeamID: String?
    private var verificationHandler: ((String?) -> Void)?
    @Published private(set) var twoFactorMessage = ""
    private var verificationOperation: MoreRamOperationState.Token?
    private var cancellationRequested = false
    private var hitNonInteractiveTwoFactor = false
    private var didRunLaunchAutoCheck = false

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.unlockedBundleIDsKey) ?? []
        self.unlockedBundleIDs = Set(saved.map { $0.lowercased() })
        // Settings saved by earlier versions name the old default server.
        if MoreRamAnisette.normalizeBaseURL(URL(string: anisetteServerURL) ?? MoreRamGrandSlam.endpoint).absoluteString
            == MoreRamGrandSlam.retiredDefaultServer {
            anisetteServerURL = MoreRamAnisette.defaultServerURL
        }
    }

    var isSignedIn: Bool { account != nil && session != nil && !teams.isEmpty }
    var currentBundleID: String { Bundle.main.bundleIdentifier ?? "com.henge.app" }

    var currentBuildTag: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "0.4.1"
        let build = info["CFBundleVersion"] as? String ?? "108"
        return "\(version)-\(build)"
    }

    var shouldShowHomeNotice: Bool {
        guard !Entitlements.increasedMemory else { return false }
        switch autoState {
        case .checking, .unlockedPendingRefresh, .needsTwoFactor:
            return true
        case .needsSetup, .failed:
            return dismissedHomePromptBuild != currentBuildTag
        case .idle, .alreadyActive:
            return false
        }
    }

    var hasStoredCredentials: Bool {
        !(MoreRamKeychain.shared.appleIDEmail ?? "").isEmpty &&
        !(MoreRamKeychain.shared.appleIDPassword ?? "").isEmpty
    }

    var hasStoredAnisette: Bool {
        !(MoreRamKeychain.shared.identifier ?? "").isEmpty &&
        !(MoreRamKeychain.shared.adiPb ?? "").isEmpty
    }

    var selectedTeam: Team? {
        teams.first(where: { $0.identifier == selectedTeamID }) ?? teams.first
    }

    var installedSignerApp: (name: String, url: URL)? {
        let candidates = [("SideStore", "sidestore://"), ("AltStore", "altstore://")]
        for (name, scheme) in candidates {
            if let url = URL(string: scheme), UIApplication.shared.canOpenURL(url) {
                return (name, url)
            }
        }
        return nil
    }

    func appendLog(_ message: String) {
        statusLogs.append(message)
        if statusLogs.count > 40 {
            statusLogs.removeFirst(statusLogs.count - 40)
        }
    }

    func dismissHomePromptForThisBuild() {
        dismissedHomePromptBuild = currentBuildTag
    }

    /// Runs automatically once per launch when iDream becomes active.
    func autoUnlockOnLaunchIfNeeded() async {
        if Entitlements.increasedMemory {
            autoState = .alreadyActive
            recordUnlocked(bundleIdentifier: currentBundleID)
            HengeLog.log("moreram", "increased-memory-limit is active at launch")
            return
        }

        if unlockedBundleIDs.contains(currentBundleID.lowercased()) {
            autoState = .unlockedPendingRefresh(currentBundleID)
            HengeLog.log("moreram", "bundle \(currentBundleID) already unlocked on Apple server; waiting for signer Refresh")
            return
        }

        guard !didRunLaunchAutoCheck else { return }
        didRunLaunchAutoCheck = true

        guard autoEnableOnLaunch else {
            autoState = .needsSetup
            return
        }

        guard hasStoredCredentials else {
            autoState = .needsSetup
            return
        }

        appleID = MoreRamKeychain.shared.appleIDEmail ?? appleID
        password = MoreRamKeychain.shared.appleIDPassword ?? password
        HengeLog.log("moreram", "starting silent automatic INCREASED_MEMORY_LIMIT check")
        await performSignInAndAutoUnlock(interactive: false)
    }

    func importSideStoreJSON(url: URL) {
        errorMessage = nil
        successBanner = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            signOut(clearSavedCredentials: false)
            let imported = try MoreRamSideStoreAccount.importAndStore(from: data)
            appleID = imported.email
            password = imported.password
            appendLog("Imported SideStore account data (\(imported.email)).")
            let queuedOperation = operationState.begin(.authentication)
            Task {
                await performSignInAndAutoUnlock(interactive: true, scheduledOperation: queuedOperation)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func signIn() async {
        await performSignInAndAutoUnlock(interactive: true)
    }

    private func performSignInAndAutoUnlock(interactive: Bool, scheduledOperation: MoreRamOperationState.Token? = nil) async {
        if let scheduledOperation {
            guard operationState.isCurrent(scheduledOperation) else { return }
        }
        defer {
            if let scheduledOperation {
                operationState.finish(scheduledOperation)
            }
        }
        guard !isAuthenticating else { return }
        let trimmedID = appleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let signInPassword = password
        let storeCredentials = rememberCredentials
        guard !trimmedID.isEmpty, !signInPassword.isEmpty else {
            if interactive {
                errorMessage = MoreRamError.missingCredentials.localizedDescription
            } else {
                autoState = .needsSetup
            }
            return
        }
        guard let serverURL = URL(string: anisetteServerURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              serverURL.scheme == "https" || serverURL.scheme == "http" else {
            if interactive {
                errorMessage = MoreRamError.invalidServerURL.localizedDescription
            } else {
                autoState = .failed(MoreRamError.invalidServerURL.localizedDescription)
            }
            return
        }

        errorMessage = nil
        successBanner = nil
        if interactive {
            statusLogs.removeAll()
        }
        operationState.invalidateAll()
        let operation = operationState.begin(.authentication)
        isLoadingAppIDs = false
        updatingAppID = nil
        requiresManualAppIDSelection = false
        isAuthenticating = true
        cancellationRequested = false
        hitNonInteractiveTwoFactor = false
        if !Entitlements.increasedMemory {
            autoState = .checking
        }

        defer {
            if operationState.finish(operation) {
                isAuthenticating = false
                clearVerificationState()
            }
        }

        do {
            let log: (String) -> Void = { [weak self] line in
                guard let self, self.operationState.isCurrent(operation) else { return }
                self.appendLog(line)
            }
            let servers = MoreRamGrandSlam.serverOrder(chosen: serverURL.absoluteString).compactMap(URL.init(string:)).map {
                MoreRamAnisette(
                    serverURL: $0,
                    clientInfo: anisetteClientInfo,
                    userAgent: anisetteUserAgent,
                    operationIsCurrent: { [weak self] in
                        guard let self else { return false }
                        return self.operationState.isCurrent(operation) && !self.cancellationRequested
                    },
                    logHandler: log
                )
            }

            appendLog("Authenticating with Apple Developer Services…")
            let signIn = MoreRamSignIn(
                appleID: trimmedID,
                password: signInPassword,
                interactive: interactive,
                log: log,
                checkCurrent: { [weak self] in
                    guard let self else { throw CancellationError() }
                    try self.checkAuthentication(operation)
                },
                prompt: { [weak self] source, retry in
                    await withCheckedContinuation { continuation in
                        guard let self else {
                            continuation.resume(returning: nil)
                            return
                        }
                        self.handleVerification(source: source, retry: retry, interactive: interactive, operation: operation) {
                            continuation.resume(returning: $0)
                        }
                    }
                }
            )
            let (authedAccount, authedSession) = try await signIn.run(servers: servers)

            try checkAuthentication(operation)

            account = authedAccount
            session = authedSession
            if storeCredentials {
                MoreRamKeychain.shared.appleIDEmail = trimmedID
                MoreRamKeychain.shared.appleIDPassword = signInPassword
            } else {
                MoreRamKeychain.shared.clearCredentials()
            }

            appendLog("Signed in. Fetching developer teams…")
            let fetchedTeams = try await AppleAPI.shared.fetchTeamsForAccount(
                account: authedAccount,
                session: authedSession
            )
            try checkAuthentication(operation)
            guard !fetchedTeams.isEmpty else {
                throw MoreRamError.noTeamsFound
            }

            teams = fetchedTeams
            selectedTeamID = fetchedTeams.first?.identifier ?? ""
            try await autoMatchAndUnlockAppIDs(teams: fetchedTeams, session: authedSession, operation: operation)
        } catch {
            guard operationState.isCurrent(operation) else { return }
            if hitNonInteractiveTwoFactor && !interactive {
                appendLog("Background auto-enable requires two-factor authentication. Tap to enter your verification code.")
                autoState = .needsTwoFactor
                return
            }
            if error is CancellationError || cancellationRequested {
                appendLog("Sign-in verification cancelled.")
                if !Entitlements.increasedMemory {
                    autoState = hasStoredCredentials ? .failed("Verification cancelled.") : .needsSetup
                }
            } else {
                let message = error.localizedDescription
                errorMessage = message
                appendLog("Failed: \(message)")
                if !Entitlements.increasedMemory {
                    autoState = .failed(message)
                }
            }
        }
    }

    private func checkAuthentication(_ operation: MoreRamOperationState.Token) throws {
        try operationState.check(operation)
        guard !cancellationRequested else { throw CancellationError() }
    }

    private func autoMatchAndUnlockAppIDs(teams: [Team], session: AppleAPISession, operation: MoreRamOperationState.Token) async throws {
        var firstTeamItems: [MoreRamAppIDItem] = []
        var matchedTeam: Team?
        var matchedItems: [MoreRamAppIDItem] = []
        var matchedCandidate: MoreRamAppIDItem?

        for (index, team) in teams.enumerated() {
            do {
                try checkAuthentication(operation)
                let ids = try await AppleAPI.shared.fetchAppIDsForTeam(team: team, session: session)
                try checkAuthentication(operation)
                let sorted = Self.sortItems(ids.map { MoreRamAppIDItem(appID: $0) })
                if index == 0 {
                    firstTeamItems = sorted
                }
                if let exact = sorted.first(where: \.isCurrentApp) {
                    matchedTeam = team
                    matchedItems = sorted
                    matchedCandidate = exact
                    break
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try checkAuthentication(operation)
                appendLog("Skipped fetching App IDs for team \(team.name): \(error.localizedDescription)")
            }
        }

        if let matchedTeam {
            selectedTeamID = matchedTeam.identifier
            appIDs = matchedItems
            appIDsTeamID = matchedTeam.identifier
        } else {
            appIDs = firstTeamItems
            appIDsTeamID = teams.first?.identifier
        }

        guard let target = matchedCandidate else {
            requiresManualAppIDSelection = true
            let notice = "Could not find an App ID matching the current iDream bundle (\(currentBundleID)). Select one manually from the list below."
            errorMessage = notice
            appendLog(notice)
            if !Entitlements.increasedMemory {
                autoState = .failed(notice)
            }
            return
        }

        appendLog("Matched target App ID: \(target.bundleIdentifier). Enabling increased memory limit with Apple…")
        await enableIncreasedMemory(for: target)
        try checkAuthentication(operation)
    }

    func submitTwoFactorCode() {
        guard !isSubmittingTwoFactor,
              let handler = verificationHandler,
              let operation = verificationOperation,
              operationState.isCurrent(operation),
              !cancellationRequested else { return }
        let code = twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else {
            cancelTwoFactor()
            return
        }
        verificationHandler = nil
        verificationOperation = nil
        isSubmittingTwoFactor = true
        needsTwoFactor = false
        handler(code)
    }

    func handleTwoFactorDismissedIfNeeded() {
        guard !needsTwoFactor, verificationHandler != nil, !isSubmittingTwoFactor else { return }
        cancelTwoFactor()
    }

    func cancelTwoFactor() {
        cancellationRequested = true
        let handler = verificationHandler
        clearVerificationState()
        handler?(nil)
    }

    func loadAppIDs() async {
        guard !isAuthenticating, updatingAppID == nil else { return }
        guard let team = selectedTeam, let session else {
            errorMessage = MoreRamError.notSignedIn.localizedDescription
            return
        }
        let operation = operationState.begin(.appIDs, teamID: team.identifier)
        isLoadingAppIDs = true
        errorMessage = nil
        defer {
            if operationState.finish(operation) {
                isLoadingAppIDs = false
            }
        }

        do {
            let ids = try await AppleAPI.shared.fetchAppIDsForTeam(team: team, session: session)
            try operationState.check(operation, selectedTeamID: selectedTeamID)
            appIDs = Self.sortItems(ids.map { MoreRamAppIDItem(appID: $0) })
            appIDsTeamID = team.identifier
            appendLog("Loaded \(appIDs.count) App IDs.")
        } catch {
            guard operationState.isCurrent(operation, selectedTeamID: selectedTeamID),
                  !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }

    func enableIncreasedMemory(for item: MoreRamAppIDItem) async {
        guard updatingAppID == nil, !isLoadingAppIDs else { return }
        guard let team = selectedTeam, let session else {
            errorMessage = MoreRamError.notSignedIn.localizedDescription
            return
        }
        guard appIDsTeamID == team.identifier,
              appIDs.contains(where: { $0.id == item.id && $0.bundleIdentifier == item.bundleIdentifier }) else {
            errorMessage = "The App ID list has changed. Refresh and try again."
            return
        }
        let operation = operationState.begin(.capabilityUpdate, teamID: team.identifier)
        updatingAppID = item.id
        errorMessage = nil
        successBanner = nil
        defer {
            if operationState.finish(operation) {
                updatingAppID = nil
            }
        }

        var capabilities = ["INCREASED_MEMORY_LIMIT"]
        let requestedExtended = includeExtendedVirtualAddressing
        let tryExtended = requestedExtended || team.type != .free
        if tryExtended {
            capabilities.append("EXTENDED_VIRTUAL_ADDRESSING")
        }

        do {
            try operationState.check(operation, selectedTeamID: selectedTeamID)
            let updated: AppID
            var appliedCapabilities = capabilities
            do {
                updated = try await AppleAPI.shared.updateAppID(
                    item.appID,
                    capabilities: capabilities,
                    team: team,
                    session: session
                )
            } catch {
                try operationState.check(operation, selectedTeamID: selectedTeamID)
                guard tryExtended, !requestedExtended, !(error is CancellationError) else { throw error }
                appliedCapabilities = ["INCREASED_MEMORY_LIMIT"]
                appendLog("This team does not support Extended Virtual Addressing; falling back to INCREASED_MEMORY_LIMIT…")
                updated = try await AppleAPI.shared.updateAppID(
                    item.appID,
                    capabilities: appliedCapabilities,
                    team: team,
                    session: session
                )
            }
            try operationState.check(operation, selectedTeamID: selectedTeamID)
            if let idx = appIDs.firstIndex(where: { $0.id == item.id }) {
                appIDs[idx] = MoreRamAppIDItem(appID: updated, didJustUnlock: true)
            }
            recordUnlocked(bundleIdentifier: item.bundleIdentifier)
            let extras = appliedCapabilities.contains("EXTENDED_VIRTUAL_ADDRESSING") ? " (including Extended Virtual Addressing)" : ""
            successBanner = "Automatically enabled the increased memory entitlement\(extras) for \(item.bundleIdentifier) with Apple! Simply tap Refresh once in your signing app for it to take effect permanently."
            if item.isCurrentApp {
                requiresManualAppIDSelection = false
                autoState = Entitlements.increasedMemory ? .alreadyActive : .unlockedPendingRefresh(item.bundleIdentifier)
            }
            appendLog("Enabled: \(item.bundleIdentifier) -> \(appliedCapabilities.joined(separator: ", "))")
        } catch {
            guard operationState.isCurrent(operation, selectedTeamID: selectedTeamID),
                  !(error is CancellationError) else { return }
            let message = error.localizedDescription
            errorMessage = message
            appendLog("Failed to update \(item.bundleIdentifier): \(message)")
            if item.isCurrentApp && !Entitlements.increasedMemory {
                autoState = .failed(message)
            }
        }
    }

    func signOut(clearSavedCredentials: Bool) {
        invalidateInFlightOperations()
        account = nil
        session = nil
        teams = []
        selectedTeamID = ""
        appIDs = []
        appIDsTeamID = nil
        requiresManualAppIDSelection = false
        successBanner = nil
        errorMessage = nil
        if clearSavedCredentials {
            appleID = ""
            password = ""
            MoreRamKeychain.shared.clearCredentials()
            unlockedBundleIDs.removeAll()
            UserDefaults.standard.removeObject(forKey: Self.unlockedBundleIDsKey)
            didRunLaunchAutoCheck = false
        }
        if Entitlements.increasedMemory {
            autoState = .alreadyActive
        } else if unlockedBundleIDs.contains(currentBundleID.lowercased()) {
            autoState = .unlockedPendingRefresh(currentBundleID)
        } else {
            autoState = .needsSetup
        }
    }

    func resetAnisetteCache() {
        signOut(clearSavedCredentials: false)
        MoreRamKeychain.shared.clearAnisette()
        appendLog("Cleared local Anisette device cache. The device will re-provision on next sign-in.")
    }

    private func invalidateInFlightOperations() {
        operationState.invalidateAll()
        cancellationRequested = true
        let handler = verificationHandler
        clearVerificationState()
        isAuthenticating = false
        isLoadingAppIDs = false
        updatingAppID = nil
        handler?(nil)
    }

    private func clearVerificationState() {
        verificationHandler = nil
        verificationOperation = nil
        needsTwoFactor = false
        twoFactorCode = ""
        isSubmittingTwoFactor = false
    }

    private func recordUnlocked(bundleIdentifier: String) {
        let lower = bundleIdentifier.lowercased()
        if unlockedBundleIDs.insert(lower).inserted {
            UserDefaults.standard.set(Array(unlockedBundleIDs).sorted(), forKey: Self.unlockedBundleIDsKey)
        }
    }

    private static func sortItems(_ items: [MoreRamAppIDItem]) -> [MoreRamAppIDItem] {
        items.sorted { lhs, rhs in
            if lhs.isCurrentApp != rhs.isCurrentApp { return lhs.isCurrentApp }
            if lhs.isLikelyHengeOrIPac != rhs.isLikelyHengeOrIPac { return lhs.isLikelyHengeOrIPac }
            return lhs.bundleIdentifier.localizedCaseInsensitiveCompare(rhs.bundleIdentifier) == .orderedAscending
        }
    }

    private func handleVerification(source: MoreRamSignIn.CodeSource, retry: Bool, interactive: Bool, operation: MoreRamOperationState.Token, handler: @escaping (String?) -> Void) {
        guard operationState.isCurrent(operation), !cancellationRequested else {
            handler(nil)
            return
        }
        guard interactive else {
            hitNonInteractiveTwoFactor = true
            handler(nil)
            return
        }
        verificationHandler = handler
        verificationOperation = operation
        let instructions = source == .text
            ? "Enter the 6-digit verification code Apple sent by text message."
            : "Enter the 6-digit verification code sent to your trusted Apple devices."
        twoFactorMessage = retry ? "That code was not correct. " + instructions : instructions
        twoFactorCode = ""
        isSubmittingTwoFactor = false
        needsTwoFactor = true
    }
}
