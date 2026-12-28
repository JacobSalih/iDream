import Foundation
import StosSign_API
import StosSign_Auth
import StosSign_Common

/// Signs in to Apple the way it has required since 2026-12-25 (see MoreRamGrandSlam). StosSign still
/// does the SRP arithmetic and everything after the token; its own sign-in no longer gets through.
@MainActor
final class MoreRamSignIn {
    enum CodeSource { case devices, text }

    /// Asks the user for a code; nil cancels. `retry` is set after a wrong one.
    typealias CodePrompt = (_ source: CodeSource, _ retry: Bool) async -> String?

    private enum Failure: LocalizedError {
        case identityRefused
        case serverUnsuitable(Int)
        case apple(code: Int, message: String)
        case blocked(Int)
        case textCode(String)
        case tooManyRounds
        case malformed(String)

        var errorDescription: String? {
            switch self {
            case .identityRefused:
                return "Apple turned down every device identity the anisette servers made (-29004). This is not about your password. Try again in a few minutes."
            case .serverUnsuitable(let code):
                return "Apple does not accept data from this anisette server (\(code)). Reset the anisette settings below and try again."
            case .apple(let code, let message):
                return MoreRamGrandSlam.explanation(code: code, message: message)
            case .blocked(let status):
                return "Apple's sign-in service turned the request away (HTTP \(status)). Try again later."
            case .textCode(let detail):
                return "Apple could not verify a code by text message: \(detail)"
            case .tooManyRounds:
                return "Apple kept asking for verification codes. Try again later."
            case .malformed(let step):
                return "Apple sent an answer iDream could not read (\(step))."
            }
        }
    }

    private struct Proof {
        let context: GSAContext
        let status: [String: Any]
        let secrets: [String: Any]
        let dsid: String
        let idmsToken: String
    }

    private let appleID: String
    private let password: String
    private let interactive: Bool
    private let log: (String) -> Void
    private let checkCurrent: () throws -> Void
    private let prompt: CodePrompt
    private let network: URLSession

    init(appleID: String, password: String, interactive: Bool,
         log: @escaping (String) -> Void, checkCurrent: @escaping () throws -> Void, prompt: @escaping CodePrompt) {
        self.appleID = appleID.lowercased()
        self.password = password
        self.interactive = interactive
        self.log = log
        self.checkCurrent = checkCurrent
        self.prompt = prompt
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        network = URLSession(configuration: config)
    }

    deinit { network.finishTasksAndInvalidate() }

    /// Tries each anisette server in turn. Only trouble with a server moves on to the next one:
    /// an answer about the account is final.
    func run(servers: [MoreRamAnisette]) async throws -> (Account, AppleAPISession) {
        var lastError: Error = Failure.identityRefused
        for (index, anisette) in servers.enumerated() {
            do {
                return try await signIn(anisette: anisette)
            } catch {
                try checkCurrent()
                guard interactive, Self.isServerTrouble(error) else { throw error }
                lastError = error
                log("\(anisette.host): \(error.localizedDescription)")
                if index + 1 < servers.count {
                    // Keep the identity through a network failure: it may already be trusted.
                    if case .serverUnsuitable = error as? Failure { MoreRamKeychain.shared.clearAnisette() }
                    log("Trying another anisette server…")
                }
            }
        }
        throw lastError
    }

    private static func isServerTrouble(_ error: Error) -> Bool {
        if error is MoreRamError { return true }
        if let error = error as? URLError { return error.code != .cancelled }
        switch error as? Failure {
        case .identityRefused, .serverUnsuitable: return true
        default: return false
        }
    }

    private func signIn(anisette: MoreRamAnisette) async throws -> (Account, AppleAPISession) {
        // Each accepted code is followed by a new password proof.
        for _ in 0..<4 {
            let proof = try await provePassword(anisette: anisette)
            switch MoreRamGrandSlam.nextStep(status: proof.status) {
            case .requestDeviceCode:
                try await confirmDeviceCode(proof, anisette: anisette, request: true)
            case .deviceCodeAlreadySent:
                try await confirmDeviceCode(proof, anisette: anisette, request: false)
            case .requestTextCode:
                try await confirmTextCode(proof, anisette: anisette)
            case .signedIn:
                guard let session = try await fetchToken(proof, anisette: anisette) else {
                    try await confirmDeviceCode(proof, anisette: anisette, request: true)
                    continue
                }
                let account = try await AppleAPI.shared.fetchAccount(session: session)
                return (account, session)
            }
        }
        throw Failure.tooManyRounds
    }

    // MARK: Password

    private func provePassword(anisette: MoreRamAnisette) async throws -> Proof {
        // A silent attempt keeps the identity it has: a new one always needs a code.
        let limit = interactive ? MoreRamGrandSlam.identitiesPerServer : 1
        for attempt in 1...limit {
            let data = try await anisette.getAnisetteData()
            try checkCurrent()
            let context = GSAContext(username: appleID, password: password)
            guard let publicKey = context.start() else { throw AppleAPIError.authenticationHandshakeFailed }
            let first = try await send([
                "A2k": publicKey, "cpd": clientData(data), "ps": ["s2k", "s2k_fo"], "o": "init", "u": appleID
            ], anisette: data, namingApp: true)
            let status = first["Status"] as? [String: Any] ?? [:]
            if MoreRamGrandSlam.verdict(status: status) == .identityRefused {
                guard interactive else { throw Failure.identityRefused }
                MoreRamKeychain.shared.clearAnisette()
                log("Apple turned down this device identity (\(attempt) of up to \(limit)); making another. This is normal and can take a few minutes…")
                continue
            }
            try Self.check(status)
            return try await complete(first, context: context, data: data)
        }
        throw Failure.identityRefused
    }

    private func complete(_ first: [String: Any], context: GSAContext, data: AnisetteData) async throws -> Proof {
        guard let challenge = first["c"] as? String, let salt = first["s"] as? Data,
              let iterations = first["i"] as? Int, let serverKey = first["B"] as? Data else {
            throw Failure.malformed("init")
        }
        context.salt = salt
        context.serverPublicKey = serverKey
        guard let message = context.makeVerificationMessage(
            iterations: iterations, isHexadecimal: first["sp"] as? String == "s2k_fo") else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        let second = try await send([
            "c": challenge, "cpd": clientData(data), "M1": message, "o": "complete", "u": appleID
        ], anisette: data, namingApp: true)
        let status = second["Status"] as? [String: Any] ?? [:]
        try Self.check(status)
        guard let serverProof = second["M2"] as? Data, let encrypted = second["spd"] as? Data else {
            throw Failure.malformed("complete")
        }
        guard context.verifyServerVerificationMessage(serverProof),
              let decrypted = encrypted.decryptedCBC(context: context) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        guard let secrets = Self.plist(decrypted),
              let dsid = secrets["adsid"] as? String, let token = secrets["GsIdmsToken"] as? String else {
            throw Failure.malformed("complete data")
        }
        context.dsid = dsid
        log("Apple accepted the password.")
        return Proof(context: context, status: status, secrets: secrets, dsid: dsid, idmsToken: token)
    }

    // MARK: Token

    /// The Xcode services token, or nil when Apple still wants a second factor.
    private func fetchToken(_ proof: Proof, anisette: MoreRamAnisette) async throws -> AppleAPISession? {
        guard let sessionKey = proof.secrets["sk"] as? Data, let cookie = proof.secrets["c"] as? Data else {
            throw Failure.malformed("session key")
        }
        let app = MoreRamGrandSlam.xcodeTokenApp
        proof.context.sessionKey = sessionKey
        guard let checksum = proof.context.makeChecksum(appName: app) else {
            throw AppleAPIError.authenticationHandshakeFailed
        }
        // The one-time password may have run out while the user typed a code.
        let data = try await anisette.getAnisetteData()
        let reply = try await send([
            "app": [app], "c": cookie, "checksum": checksum, "cpd": clientData(data),
            "o": "apptokens", "t": proof.idmsToken, "u": proof.dsid
        ], anisette: data, namingApp: false)
        let status = reply["Status"] as? [String: Any] ?? [:]
        if MoreRamGrandSlam.verdict(status: status) == .secondFactorPending { return nil }
        try Self.check(status)
        guard let encrypted = reply["et"] as? Data,
              let decrypted = encrypted.decryptedGCM(context: proof.context),
              let tokens = Self.plist(decrypted)?["t"] as? [String: Any],
              let token = (tokens[app] as? [String: Any])?["token"] as? String else {
            throw Failure.malformed("token")
        }
        return AppleAPISession(dsid: proof.dsid, authToken: token, anisetteData: data)
    }

    // MARK: Second factor

    private func confirmDeviceCode(_ proof: Proof, anisette: MoreRamAnisette, request: Bool) async throws {
        if request, interactive {
            let url = URL(string: "https://gsa.apple.com/auth/verify/trusteddevice")!
            let data = try await anisette.getAnisetteData()
            // Apple may refuse this page yet have pushed a code with the password, so ask either way.
            let reply = try? await network.data(for: secondFactorRequest(url, proof, data, json: false))
            let status = (reply?.1 as? HTTPURLResponse)?.statusCode ?? 0
            log((200..<300).contains(status)
                ? "Apple sent a code to your trusted devices."
                : "Apple did not confirm sending a code (HTTP \(status)). Enter it if one arrived.")
        }
        for attempt in 0..<3 {
            let code = try await askForCode(.devices, retry: attempt > 0)
            let url = URL(string: "https://gsa.apple.com/grandslam/GsService2/validate")!
            var request = secondFactorRequest(url, proof, try await anisette.getAnisetteData(), json: false)
            request.setValue(code, forHTTPHeaderField: "security-code")
            let (body, response) = try await network.data(for: request)
            try checkCurrent()
            guard let reply = Self.plist(body) else {
                throw Failure.blocked((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            if MoreRamGrandSlam.verdict(status: reply) == .wrongCode { continue }
            try Self.check(reply)
            return
        }
        throw AppleAPIError.incorrectVerificationCode
    }

    private func confirmTextCode(_ proof: Proof, anisette: MoreRamAnisette) async throws {
        guard interactive else {
            _ = try await askForCode(.text, retry: false)
            return
        }
        let numbersURL = URL(string: "https://gsa.apple.com/auth")!
        let data = try await anisette.getAnisetteData()
        var phoneID = 1
        if let (body, _) = try? await network.data(for: secondFactorRequest(numbersURL, proof, data, json: true)),
           let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
           let numbers = json["trustedPhoneNumbers"] as? [[String: Any]] {
            let ids = numbers.compactMap { ($0["id"] as? NSNumber)?.intValue }
            if let first = ids.first, !ids.contains(phoneID) { phoneID = first }
        }

        var send = secondFactorRequest(URL(string: "https://gsa.apple.com/auth/verify/phone")!, proof, data, json: true)
        send.httpMethod = "PUT"
        send.httpBody = try JSONSerialization.data(withJSONObject: ["phoneNumber": ["id": phoneID], "mode": "sms"])
        let (body, response) = try await network.data(for: send)
        try checkCurrent()
        switch MoreRamGrandSlam.textCodeReply(
            httpStatus: (response as? HTTPURLResponse)?.statusCode ?? 0, body: body, phoneID: phoneID) {
        case .sent(let id):
            phoneID = id
            log("Apple sent a code by text message.")
        case .refused:
            log("Apple will not text a code to this sign-in; asking your trusted devices instead.")
            try await confirmDeviceCode(proof, anisette: anisette, request: true)
            return
        case .failed(let detail):
            throw Failure.textCode(detail)
        }

        for attempt in 0..<3 {
            let code = try await askForCode(.text, retry: attempt > 0)
            let url = URL(string: "https://gsa.apple.com/auth/verify/phone/securitycode")!
            var verify = secondFactorRequest(url, proof, try await anisette.getAnisetteData(), json: true)
            verify.httpMethod = "POST"
            verify.httpBody = try JSONSerialization.data(withJSONObject: [
                "securityCode": ["code": code], "phoneNumber": ["id": phoneID], "mode": "sms"
            ])
            let (body, response) = try await network.data(for: verify)
            try checkCurrent()
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return }
            let error = MoreRamGrandSlam.serviceError((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])
            if error?.code == "-21669" { continue }
            throw Failure.textCode(error.map { "\($0.message) (\($0.code))" } ?? "HTTP \(status)")
        }
        throw AppleAPIError.incorrectVerificationCode
    }

    private func askForCode(_ source: CodeSource, retry: Bool) async throws -> String {
        let code = await prompt(source, retry)
        try checkCurrent()
        guard let code else { throw AppleAPIError.requiresTwoFactorAuthentication }
        return code
    }

    // MARK: Requests

    private func clientData(_ data: AnisetteData) -> [String: Any] {
        [
            "bootstrap": true, "icscrec": true, "pbe": false, "prkgen": true, "svct": "iCloud",
            "loc": data.locale.identifier,
            "X-Apple-Locale": data.locale.identifier,
            "X-Apple-I-MD": data.oneTimePassword,
            "X-Apple-I-MD-M": data.machineID,
            "X-Mme-Device-Id": data.deviceUniqueIdentifier,
            "X-Apple-I-MD-LU": data.localUserID,
            "X-Apple-I-MD-RINFO": data.routingInfo,
            "X-Apple-I-SRL-NO": data.deviceSerialNumber,
            "X-Apple-I-Client-Time": Authentication.dateFormatter.string(from: data.date),
            "X-Apple-I-TimeZone": data.timeZone.abbreviation() ?? "GMT"
        ]
    }

    private func send(_ parameters: [String: Any], anisette: AnisetteData, namingApp: Bool) async throws -> [String: Any] {
        var request = URLRequest(url: MoreRamGrandSlam.endpoint)
        request.httpMethod = "POST"
        request.httpBody = try PropertyListSerialization.data(
            fromPropertyList: ["Header": ["Version": "1.0.1"], "Request": parameters], format: .xml, options: 0)
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(anisette.deviceDescription, forHTTPHeaderField: "X-Mme-Client-Info")
        request.setValue(MoreRamAnisette.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        if namingApp {
            request.setValue(MoreRamGrandSlam.clientAppName, forHTTPHeaderField: "X-Apple-Client-App-Name")
            request.setValue(MoreRamGrandSlam.clientBundleID, forHTTPHeaderField: "X-Apple-I-Client-Bundle-Id")
        }
        var httpStatus = 0
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 5_000_000_000) }
            try checkCurrent()
            let (body, response) = try await network.data(for: request)
            try checkCurrent()
            httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let reply = Self.plist(body)?["Response"] as? [String: Any], reply["Status"] is [String: Any] {
                return reply
            }
            // Apple's edge now and then answers a good request with an HTML 503.
            guard httpStatus == 429 || httpStatus >= 500 else { break }
        }
        throw Failure.blocked(httpStatus)
    }

    private func secondFactorRequest(_ url: URL, _ proof: Proof, _ data: AnisetteData, json: Bool) -> URLRequest {
        var request = Authentication.makeTwoFactorCodeRequest(
            url: url, dsid: proof.dsid, idmsToken: proof.idmsToken, anisetteData: data)
        if json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        return request
    }

    private static func check(_ status: [String: Any]) throws {
        switch MoreRamGrandSlam.verdict(status: status) {
        case .ok: return
        case .identityRefused: throw Failure.identityRefused
        case .serverUnsuitable: throw Failure.serverUnsuitable((status["ec"] as? NSNumber)?.intValue ?? 0)
        case .secondFactorPending: throw AppleAPIError.requiresTwoFactorAuthentication
        case .wrongCode: throw AppleAPIError.incorrectVerificationCode
        case .failed(let code, let message): throw Failure.apple(code: code, message: message)
        }
    }

    private static func plist(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
