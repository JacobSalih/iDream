import Foundation

/// The rules Apple's sign-in service (GrandSlam) applies to third-party clients, kept free of
/// UI and networking so tests/test_more_ram.swift can check them on the Mac.
enum MoreRamGrandSlam {
    static let endpoint = URL(string: "https://gsa.apple.com/grandslam/GsService2")!
    static let xcodeTokenApp = "com.apple.gs.xcode.auth"

    /// Since 2026-12-25 Apple answers an `init` that names no app with -20970, "Your account
    /// information was entered incorrectly", without looking at the account. Any name will do.
    static let clientAppName = "iDream"
    static let clientBundleID = "com.henge.app"

    /// Anisette servers running Apple's macOS library. Apple refuses the Xcode token (-80046) to
    /// data made with its Android library, which older community servers run.
    static let servers = [
        "https://ani.iloader.app",
        "https://ani3.stikstore.app",
        "https://new.ani.sidestore.io"
    ]
    static let retiredDefaultServer = "https://ani.sidestore.io"

    /// Apple refuses most newly made anisette identities (-29004) and never changes its mind about
    /// one, so sign-in makes new ones until one is accepted.
    static let identitiesPerServer = 20

    /// The chosen server first, then the others to fall back on.
    static func serverOrder(chosen: String) -> [String] {
        func key(_ s: String) -> String {
            var s = s.lowercased()
            while s.hasSuffix("/") { s.removeLast() }
            return s
        }
        return [chosen] + servers.filter { key($0) != key(chosen) }.prefix(1)
    }

    /// Apple's edge answers HTTP 503 to clients that spell their system `macOS` (since 2026-11-20)
    /// or name Xcode as the signing-in program (since 2026-09).
    static func acceptedClientInfo(_ clientInfo: String) -> String {
        clientInfo
            .replacingOccurrences(of: "<macOS;", with: "<Mac OS X;")
            .replacingOccurrences(of: #"\(com\.apple\.dt\.Xcode/[^)]*\)"#, with: "(com.apple.akd/1.0)", options: .regularExpression)
    }

    enum Verdict: Equatable {
        case ok
        case identityRefused            // -29004, or made under other client info: make another
        case serverUnsuitable           // -80045/-80046/-22421: try another anisette server
        case secondFactorPending        // -22411 at `apptokens`
        case wrongCode                  // -21669
        case failed(code: Int, message: String)
    }

    static func verdict(status: [String: Any]) -> Verdict {
        let code = (status["ec"] as? NSNumber)?.intValue ?? 0
        switch code {
        case 0: return .ok
        case -29004, -22410, -23782: return .identityRefused
        case -80044, -80045, -80046, -22421: return .serverUnsuitable
        case -22411: return .secondFactorPending
        case -21669: return .wrongCode
        default: return .failed(code: code, message: status["em"] as? String ?? "Unknown error")
        }
    }

    static func explanation(code: Int, message: String) -> String {
        switch code {
        case -20970, -20101:
            return "Apple does not recognize this Apple ID. Check the email address for typos. (\(code))"
        case -22406:
            return "Apple says the password is wrong. Check it at account.apple.com; after many attempts, wait a few hours. (\(code))"
        case -20209:
            return "Apple has locked this Apple ID for now. Unlock it at iforgot.apple.com, or wait and try again. (\(code))"
        default:
            return "\(message) (\(code))"
        }
    }

    enum NextStep: Equatable {
        case signedIn
        case requestDeviceCode
        case deviceCodeAlreadySent
        case requestTextCode
    }

    /// What an accepted password still needs.
    static func nextStep(status: [String: Any]) -> NextStep {
        switch status["au"] as? String {
        case "trustedDeviceSecondaryAuth": return .requestDeviceCode
        case "secondaryAuth": return .requestTextCode
        case .some: return .signedIn    // e.g. "repair": the account has no second factor
        case nil:
            // hsc 409 with no `au`: Apple has already pushed a code to the trusted devices.
            return (status["hsc"] as? NSNumber)?.intValue == 409 ? .deviceCodeAlreadySent : .signedIn
        }
    }

    enum TextCodeReply: Equatable {
        case sent(phoneID: Int)
        case refused                    // a bare 403: Apple will not text this sign-in
        case failed(String)
    }

    static func textCodeReply(httpStatus: Int, body: Data, phoneID: Int) -> TextCodeReply {
        if (200..<300).contains(httpStatus) { return .sent(phoneID: phoneID) }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if let error = serviceError(json) {
            // Too many codes requested, but the last one is still valid.
            if error.code == "-22979" || error.code == "-22981" { return .sent(phoneID: phoneID) }
            return .failed("\(error.message) (\(error.code))")
        }
        // 412: a code is already on its way, perhaps to another of the account's numbers.
        if httpStatus == 412, let number = json?["trustedPhoneNumber"] as? [String: Any],
           let id = (number["id"] as? NSNumber)?.intValue {
            return .sent(phoneID: id)
        }
        return httpStatus == 403 ? .refused : .failed("HTTP \(httpStatus)")
    }

    static func serviceError(_ json: [String: Any]?) -> (code: String, message: String)? {
        guard let first = (json?["serviceErrors"] as? [[String: Any]])?.first else { return nil }
        let code = (first["code"] as? String) ?? (first["code"] as? NSNumber)?.stringValue ?? "?"
        return (code, first["message"] as? String ?? first["title"] as? String ?? "Unknown error")
    }
}
