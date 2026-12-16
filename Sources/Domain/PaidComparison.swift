import Foundation

/// Compare two explicit payments, without treating a missing receipt as a
/// cancellation or assigning an invoice to the dashboard's current login.
struct PaidComparison: Sendable, Equatable {
    enum Problem: Error {
        case files, paid, product, customer, adjustment, dates, mismatch, duplicate
    }
    struct Period: Sendable, Equatable {
        let start, end: Date
        let minor: Int64
    }
    let service, currency: String
    let before, after: Period
    let example: Bool
    var change: Int64 { after.minor - before.minor }

    static let sample: Self? = {
        func receipt(_ id: Int, _ dates: String, _ amount: String) -> String {
            """
            Example only
            ChatGPT Subscription
            Invoice number DEMO-\(id)
            Bill to sample@example.invalid
            \(dates)
            Amount paid $\(amount) USD
            """
        }
        return try? Self(texts: [receipt(1, "Oct 1 - Nov 1, 2026", "88.25"), receipt(2, "Nov 1 - Dec 1, 2026", "32.75")],
                         now: Date(timeIntervalSince1970: 1_800_000_000))
    }()

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    init(texts: [String], now: Date) throws {
        guard texts.count == 2 else { throw Problem.files }
        let bills = try texts.map { try Bill(text: $0) }.sorted { $0.period.start < $1.period.start }
        let a = bills[0], b = bills[1]
        guard a.number != b.number else { throw Problem.duplicate }
        guard a.service == b.service, a.currency == b.currency, a.customer == b.customer, a.subscription == b.subscription,
              a.example == b.example else { throw Problem.mismatch }
        guard a.period.end == b.period.start, b.period.start <= now else { throw Problem.dates }
        before = a.period
        after = b.period
        currency = a.currency
        service = a.service
        example = a.example
    }

    /// Raw document, bill-to address and receipt number die with the import.
    private struct Bill {
        let service, customer, currency, number: String
        let subscription: String?
        let period: Period
        let example: Bool

        init(text: String) throws {
            guard !text.isEmpty, text.utf8.count <= 96_000 else { throw Problem.files }
            let text = text.replacingOccurrences(of: "\u{00a0}", with: " ")
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\r\n", with: "\n")
            func fields(_ pattern: String) -> [[String]] {
                let s = text
                guard let exp = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
                else { return [] }
                return exp.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { match in
                    (1..<match.numberOfRanges).map { i in
                        Range(match.range(at: i), in: s).map { String(s[$0]) } ?? ""
                    }
                }
            }
            example = !fields(#"^ *(?:(?:dash island */ *|for )?(?:example|sample|demo|test)(?: only| receipt| invoice| data| purposes only)?|.*\bexample only) *$"#).isEmpty
            guard fields(#"\b(refund\w*|credit(?:s| note)?|prorat\w*|pro[- ]rated|annual\w*|yearly|unpaid|void|outstanding|past due|partial\w*|balance applied|amount due|one[- ]time|usage[- ]based|add[- ]on)\b"#).isEmpty
            else { throw Problem.adjustment }
            let services = [("ChatGPT", #"\bChatGPT (?:Plus|Go|Pro|Business|Team|Subscription)\b"#),
                            ("Claude", #"\bClaude (?:Pro|Max|Team|Subscription)\b"#),
                            ("Grok", #"\b(?:SuperGrok|Grok (?:Pro|Subscription))\b"#),
                            ("Google AI", #"\bGoogle (?:One )?AI (?:Pro|Ultra|Plus)\b"#)]
            let products = services.flatMap { service in fields("^ *" + service.1).map { _ in service } }
            guard products.count == 1 else { throw Problem.product }
            service = products[0].0
            let invoices = fields(#"^ *invoice (?:number|id|#) *:? *\s*([A-Z0-9-]{4,80}) *$"#)
            let receipts = fields(#"^ *receipt (?:number|id|#) *:? *\s*([A-Z0-9-]{4,80}) *$"#)
            guard invoices.count <= 1, receipts.count <= 1, let number = (invoices.first ?? receipts.first)?.first else { throw Problem.paid }
            self.number = number.uppercased()
            // Match only a standalone email in the billing block. A support
            // contact in the footer is shared by many unrelated customers.
            let marker = #"^ *(?:bill(?:ed)? to|customer email|paid by)\b *:? *"#
            guard fields(marker).count == 1,
                  let range = text.range(of: "(?im)" + marker, options: .regularExpression) else { throw Problem.customer }
            // Do not search beyond the first line. In particular a name
            // followed by an item or a footer is not a billing email.
            let lines = text[range.upperBound...].split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
            let index = lines.first?.isEmpty == true ? 1 : 0
            guard lines.indices.contains(index) else { throw Problem.customer }
            let address = lines[index].trimmingCharacters(in: .whitespaces).lowercased()
            guard address.range(of: #"^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,32}$"#,
                                options: .regularExpression) != nil,
                  !["@openai.com","@anthropic.com","@x.ai","@google.com"].contains(where: address.hasSuffix)
            else { throw Problem.customer }
            customer = address
            let ids = fields(#"^ *subscription (?:id|number) *:? *([A-Z0-9_-]{4,100}) *$"#)
            guard ids.count <= 1, ids.count == fields(#"^ *subscription (?:id|number)\b"#).count else { throw Problem.mismatch }
            subscription = ids.first?.first
            // A bare dollar sign is ambiguous. Require an explicit currency code.
            let amounts = fields(#"^ *amount paid *:?\s*(USD|KRW)? *([$₩]?) *([0-9]{1,10}(?:,[0-9]{3}){0,3})(?:\.([0-9]{2}))? *(USD|KRW)? *$"#)
            guard fields(#"^ *amount paid\b"#).count == 1, amounts.count == 1, let parts = amounts.first else { throw Problem.paid }
            let currencies = Set([parts[0],parts[4]].filter { !$0.isEmpty }.map { $0.uppercased() })
            guard currencies.count == 1, let code = currencies.first,
                  parts[1].isEmpty || parts[1] == (code == "USD" ? "$" : "₩"),
                  !parts[2].contains(",") || parts[2].prefix(while: { $0 != "," }).count <= 3,
                  let units = Int64(parts[2].replacingOccurrences(of: ",", with: "")), units < 10_000_000_000,
                  code == "USD" || parts[3].isEmpty || parts[3] == "00" else { throw Problem.paid }
            currency = code
            let minor = code == "USD" ? units * 100 + (Int64(parts[3]) ?? 0) : units
            guard minor > 0 else { throw Problem.paid }
            let iso = fields(#"\b(\d{4}-\d{2}-\d{2}) *(?:to|[-–—]) *(\d{4}-\d{2}-\d{2})\b"#)
            let en = fields(#"\b([A-Za-z]{3,9}) (\d{1,2})(?:,? (\d{4}))? *(?:to|[-–—]) *(?:([A-Za-z]{3,9}) )?(\d{1,2}),? (\d{4})\b"#)
            guard iso.count + en.count == 1 else { throw Problem.dates }
            let calendar = PaidComparison.calendar
            func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
                guard (2000...2100).contains(year),
                      let d = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                      calendar.component(.day, from: d) == day, calendar.component(.month, from: d) == month else { throw Problem.dates }
                return d
            }
            let start, end: Date
            if let pair = iso.first {
                func parse(_ field: String) throws -> Date {
                    let parts = field.split(separator: "-").compactMap { Int($0) }
                    guard parts.count == 3 else { throw Problem.dates }
                    return try date(parts[0], parts[1], parts[2])
                }
                start = try parse(pair[0])
                end = try parse(pair[1])
            } else if let parts = en.first {
                func month(_ token: String) throws -> Int {
                    let names = ["january","february","march","april","may","june","july","august","september","october","november","december"]
                    guard let index = names.firstIndex(where: { $0 == token.lowercased() || $0.prefix(3) == token.lowercased() })
                    else { throw Problem.dates }
                    return index + 1
                }
                let m1 = try month(parts[0]), m2 = try month(parts[3].isEmpty ? parts[0] : parts[3])
                let year = Int(parts[5]) ?? 0
                start = try date(Int(parts[2]) ?? (year - (m1 > m2 ? 1 : 0)), m1, Int(parts[1]) ?? 0)
                end = try date(year, m2, Int(parts[4]) ?? 0)
            } else { throw Problem.dates }
            guard calendar.date(byAdding: .month, value: 1, to: start) == end else { throw Problem.dates }
            period = Period(start: start, end: end, minor: minor)
        }
    }
}
