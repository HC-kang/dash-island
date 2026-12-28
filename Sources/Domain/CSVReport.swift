import Foundation

/// A spreadsheet export: UTF-8 with a BOM, and CRLF after every row.
struct CSVReport {
    private var text: String

    init(header: String) { text = "\u{feff}" + header + "\r\n" }

    mutating func add(_ cells: [String]) { text += cells.joined(separator: ",") + "\r\n" }

    var data: Data { Data(text.utf8) }

    /// Labels are user-controlled. Keep them as literal text in spreadsheet apps.
    static func field(_ raw: String) -> String {
        let flat = raw.components(separatedBy: .newlines).joined(separator: " ")
        let first = flat.trimmingCharacters(in: .whitespacesAndNewlines).first
        let prefix = first.map { "=+-@".contains($0) } == true || flat.hasPrefix("\t") ? "'" : ""
        return "\"" + prefix + flat.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Empty when unknown. A missing value is never a zero.
    static func number(_ value: Double?) -> String { value.map { String($0) } ?? "" }
}
