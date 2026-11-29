import CryptoKit
import Foundation

public struct TimeCode: Sendable {
    public let value: String
    public let remaining: Int
    public let period: Int
    public let validUntil: Date

    public var formattedValue: String {
        switch value.count {
        case 6: "\(value.prefix(3)) \(value.suffix(3))"
        case 8: "\(value.prefix(4)) \(value.suffix(4))"
        default: value
        }
    }
    public static let secretFields: Set<String> = ["otp", "TOTP Seed", "TimeOtp-Secret-Base32"]
    public static let configurationFields = secretFields.union(["TOTP Settings", "TimeOtp-Period", "TimeOtp-Length", "TimeOtp-Algorithm"])

    public static func setupURI(_ input: String, label: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("otpauth://") { return read(text) == nil ? nil : text }
        return uri(seed: text, label: label)
    }

    static func uri(seed: String, label: String, period: String = "30", digits: String = "6", algorithm: String = "SHA1") -> String? {
        let key = seed.filter { !$0.isWhitespace }.uppercased()
        var parts = URLComponents()
        parts.scheme = "otpauth"
        parts.host = "totp"
        parts.path = "/" + (label.isEmpty ? "KeyHarbor" : label)
        parts.queryItems = [URLQueryItem(name: "secret", value: key), .init(name: "period", value: period),
                            .init(name: "digits", value: digits), .init(name: "algorithm", value: algorithm)]
        guard let uri = parts.string, read(uri) != nil else { return nil }
        return uri
    }

    public static func read(_ uri: String, at date: Date = .now) -> TimeCode? {
        guard let url = URLComponents(string: uri),
              url.scheme?.lowercased() == "otpauth", url.host?.lowercased() == "totp" else { return nil }
        var options: [String: String] = [:]
        for item in url.queryItems ?? [] {
            let name = item.name.lowercased()
            guard options[name] == nil, let value = item.value else { return nil }
            options[name] = value
        }
        guard options["encoder"] == nil, let seed = options["secret"], let secret = decodeBase32(seed),
              let digits = Int(options["digits"] ?? "6"), (6...8).contains(digits),
              let period = Int(options["period"] ?? "30"), (1...86400).contains(period),
              date.timeIntervalSince1970 >= 0, date.timeIntervalSince1970 < Double(UInt64.max) else { return nil }
        let seconds = UInt64(date.timeIntervalSince1970)
        var count = (seconds / UInt64(period)).bigEndian
        let message = withUnsafeBytes(of: &count) { Data($0) }
        let key = SymmetricKey(data: secret)
        let digest: [UInt8]
        switch (options["algorithm"] ?? "SHA1").uppercased() {
        case "SHA1": digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case "SHA256": digest = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case "SHA512": digest = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        default: return nil
        }
        let offset = Int(digest[digest.count - 1] & 15)
        let number = digest[offset..<offset + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } & 0x7fffffff
        let modulus = [1_000_000, 10_000_000, 100_000_000][digits - 6]
        let remaining = period - Int(seconds % UInt64(period))
        return TimeCode(value: String(format: "%0*u", Int32(digits), number % UInt32(modulus)), remaining: remaining,
                        period: period, validUntil: Date(timeIntervalSince1970: Double(seconds) + Double(remaining)))
    }

    private static func decodeBase32(_ seed: String) -> Data? {
        var buffer: UInt16 = 0
        var bits = 0
        var padding = false
        var data = Data()
        for byte in seed.uppercased().utf8 {
            if byte == 32 { continue }
            if byte == 61 { padding = true; continue }
            guard !padding else { return nil }
            let value: UInt8
            switch byte {
            case 65...90: value = byte - 65
            case 50...55: value = byte - 50 + 26
            default: return nil
            }
            buffer = (buffer << 5) | UInt16(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                data.append(UInt8(truncatingIfNeeded: buffer >> bits))
                buffer &= (1 << bits) - 1
            }
        }
        return data.isEmpty || bits >= 5 || buffer != 0 ? nil : data
    }
}

public extension EntryDetail {
    var otpURI: String? {
        if let legacy = field("TOTP Seed") {
            let settings = field("TOTP Settings")?.reveal() ?? ""
            let parts = settings.isEmpty ? ["30", "6"] : settings.components(separatedBy: ";")
            guard parts.count == 2 else { return nil }
            return TimeCode.uri(seed: legacy.reveal(), label: row.title, period: parts[0], digits: parts[1])
        }
        if let modern = field("otp") { return modern.reveal() }
        guard let seed = field("TimeOtp-Secret-Base32") else { return nil }
        let algorithm = (field("TimeOtp-Algorithm")?.reveal() ?? "SHA1").uppercased()
            .replacingOccurrences(of: "HMAC-", with: "").replacingOccurrences(of: "-", with: "")
        return TimeCode.uri(seed: seed.reveal(), label: row.title, period: field("TimeOtp-Period")?.reveal() ?? "30",
                            digits: field("TimeOtp-Length")?.reveal() ?? "6", algorithm: algorithm)
    }

    func timeCode(at date: Date = .now) -> TimeCode? { otpURI.flatMap { TimeCode.read($0, at: date) } }
}
