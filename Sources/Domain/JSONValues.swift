import Foundation

/// Vendor JSON numbers without traps. `Int64(1e20)` or an `"inf"` string used
/// to crash the whole app on one odd response.
enum JSONNumber {
    /// Finite number from a JSON number or numeric string, else `nil`.
    static func double(_ value: Any?) -> Double? {
        let d: Double?
        if let v = value as? Double { d = v }
        else if let v = value as? Int { d = Double(v) }
        else if let v = value as? Int64 { d = Double(v) }
        else if let v = value as? NSNumber { d = v.doubleValue }
        else if let s = value as? String { d = Double(s.trimmingCharacters(in: .whitespaces)) }
        else { d = nil }
        guard let d, d.isFinite else { return nil }
        return d
    }

    /// Non-negative counter, rounded; `nil` when absent or outside `Int64`.
    static func int64(_ value: Any?) -> Int64? {
        if let i = value as? Int64 { return max(0, i) }
        if let i = value as? Int { return max(0, Int64(i)) }
        guard let d = double(value) else { return nil }
        return int64(d)
    }

    static func int64(_ value: Double) -> Int64? {
        Int64(exactly: value.rounded()).map { max(0, $0) }
    }
}

/// Vendor timestamps: ISO 8601 text or an epoch number.
/// Keep one while reading a log: the formatters are slow to build. Do not share
/// it between threads: Foundation does not promise that they are safe for that.
final class JSONDate {
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private lazy var plain = ISO8601DateFormatter()

    /// With or without fractional seconds.
    func iso(_ text: String) -> Date? {
        if let date = fractional.date(from: text) ?? plain.date(from: text) { return date }
        // macOS 26 reads these offsets above. Older systems are not checked.
        let zulu = text
            .replacingOccurrences(of: "+00:00", with: "Z")
            .replacingOccurrences(of: "+0000", with: "Z")
        guard zulu != text else { return nil }
        return fractional.date(from: zulu) ?? plain.date(from: zulu)
    }

    /// UTC with fractional seconds, as the vendor CLIs write it.
    func string(_ date: Date) -> String { fractional.string(from: date) }

    /// ISO text, or epoch seconds or milliseconds.
    func date(_ value: Any?) -> Date? {
        if let text = value as? String { return iso(text) }
        return Self.epoch(value)
    }

    /// Epoch seconds, or milliseconds when the number is too large for seconds.
    static func epoch(_ value: Any?) -> Date? {
        guard !(value is String), let number = JSONNumber.double(value) else { return nil }
        return Date(timeIntervalSince1970: number > 1e12 ? number / 1000 : number)
    }

    /// Epoch milliseconds, or `nil` for a date too far away to write as one.
    static func milliseconds(_ date: Date) -> Int64? {
        Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded(.towardZero))
    }
}

/// The objects of a JSON array. Anything else in it is skipped.
func jsonObjects(_ array: Any?) -> [[String: Any]] {
    (array as? [Any] ?? []).compactMap { $0 as? [String: Any] }
}

extension Data {
    /// The top-level JSON object, or nil for anything else.
    var jsonObject: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: self)) as? [String: Any]
    }
}

extension JSONDecoder {
    /// Files this app writes keep dates as ISO 8601.
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
