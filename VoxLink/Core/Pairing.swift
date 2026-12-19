import Foundation

/// Where the PC is and the key the app uses there, read from the link that `vox-key.ps1 -Qr` puts in its QR code:
/// `https://<pc>.<tailnet>.ts.net:8445/#k=<key>&d=phone`. The key is in the fragment, which is never sent anywhere.
struct Pairing: Equatable {
    let base: URL
    let key: String
    let device: String

    enum Problem: Error, Equatable, LocalizedError {
        case notALink, notHTTPS, noKey, badDevice

        var errorDescription: String? {
            switch self {
            case .notALink: return "That isn't a Vox link."
            case .notHTTPS: return "The link must start with https:// (the PC's Tailscale address)."
            case .noKey: return "The link has no key in it. Make one on the PC with vox-key.ps1 -Qr."
            case .badDevice: return "The device name in the link must be 1 to 32 of a-z, 0-9 and -."
            }
        }
    }

    static func parse(_ text: String) -> Result<Pairing, Problem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), let scheme = parts.scheme?.lowercased(),
              let host = parts.host, !host.isEmpty else { return .failure(.notALink) }
        guard scheme == "https" else { return .failure(.notHTTPS) }

        var fields: [String: String] = [:]
        for pair in (parts.fragment ?? "").split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            fields[kv[0]] = kv[1].removingPercentEncoding ?? kv[1]
        }
        guard let key = fields["k"], !key.isEmpty else { return .failure(.noKey) }
        let device = fields["d"] ?? "phone"
        guard isDeviceName(device) else { return .failure(.badDevice) }

        var root = URLComponents()
        root.scheme = "https"
        root.host = host
        root.port = parts.port
        root.path = "/"
        guard let base = root.url else { return .failure(.notALink) }
        return .success(Pairing(base: base, key: key, device: device))
    }

    /// The router's rule for device names (protocol/http.md).
    static func isDeviceName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 32 && s.allSatisfy { ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "-" }
    }
}

/// Times as the user reads them: Phoenix time (UTC-7 all year).
enum PhoenixTime {
    private static let zone = TimeZone(identifier: "America/Phoenix") ?? TimeZone(secondsFromGMT: -7 * 3600)!

    static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }

    /// "3:44 PM", or "Dec 17, 3:44 PM" when it isn't the same Phoenix day as `now`.
    static func clock(_ iso: String, now: Date = Date()) -> String? {
        guard let d = date(iso) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = cal.isDate(d, inSameDayAs: now) ? "h:mm a" : "MMM d, h:mm a"
        return f.string(from: d)
    }

    /// "just now", "5 min", "2 h", "3 days".
    static func age(_ iso: String, now: Date = Date()) -> String? {
        guard let d = date(iso) else { return nil }
        let s = max(0, Int(now.timeIntervalSince(d)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h" }
        let days = s / 86400
        return days == 1 ? "1 day" : "\(days) days"
    }
}
