import Foundation

/// Finds emails, API keys and tokens, card numbers and (opt-in) phone numbers in one
/// line of recognised text. Precise patterns only: there is no generic "long random
/// string" rule, because commit hashes and UUIDs would trip it.
enum PrivateInfo {
    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try!NSRegularExpression(pattern: pattern, options: options)
    }

    // "icon@2x.png" is a file name, not an address.
    private static let email = regex(#"[A-Z0-9._%+-]+@(?!\d+x\.)[A-Z0-9.-]+\.[A-Z]{2,}"#, .caseInsensitive)

    /// Keeps a key from matching inside a longer identifier.
    private static let lead = #"(?<![A-Za-z0-9_-])"#
    private static let keys: [NSRegularExpression] = [
        // Text recognition often reads the l in "live" as 1 or I in monospaced fonts (Terminal).
        lead + #"sk_(?:[l1I]ive|test)_[0-9A-Za-z]{16,}"#,
        lead + #"rk_[l1I]ive_[0-9A-Za-z]{16,}"#,
        // Real keys always carry a digit; this keeps "sk-" inside hyphenated words like
        // "desk-organizer-and-chair-set" from matching.
        lead + #"sk-(?:ant-|proj-)?(?=[A-Za-z0-9_-]*\d)[A-Za-z0-9_-]{20,}"#,
        lead + #"gh[pousr]_[0-9A-Za-z]{36}(?![0-9A-Za-z])"#,
        lead + #"github_pat_[0-9A-Za-z_]{40,}"#,
        lead + #"(?:AKIA|ASIA)[0-9A-Z]{16}(?![0-9A-Za-z])"#,
        lead + #"xox[abposr]-[0-9A-Za-z-]{10,}"#,
        lead + #"AIza[0-9A-Za-z_-]{35}(?![0-9A-Za-z_-])"#,
        lead + #"eyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]{10,}"#,
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
    ].map { regex($0) }

    private static let card = regex(#"(?<!\d)\d(?:[ -]?\d){12,18}(?!\d)"#)

    private static let phone = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

    static func scan(_ text: String, kinds: Set<PrivateKind>) -> [(PrivateKind, Range<String.Index>)] {
        let whole = NSRange(text.startIndex..., in: text)
        var found: [(PrivateKind, Range<String.Index>)] = []
        func add(_ kind: PrivateKind, _ matches: [NSTextCheckingResult]) {
            for match in matches {
                guard let range = Range(match.range, in: text) else { continue }
                found.append((kind, range))
            }
        }
        if kinds.contains(.email) { add(.email, email.matches(in: text, range: whole)) }
        if kinds.contains(.key) { for re in keys { add(.key, re.matches(in: text, range: whole)) } }
        if kinds.contains(.card) {
            // The match is greedy, so "4242 4242 4242 4242 12/28" takes the expiry month with it
            // and fails Luhn; drop trailing groups until a card number is left.
            for match in card.matches(in: text, range: whole) {
                guard var range = Range(match.range, in: text) else { continue }
                while !isCardNumber(text[range]), let cut = text[range].lastIndex(where: { $0 == " " || $0 == "-" }) {
                    range = range.lowerBound..<cut
                }
                if isCardNumber(text[range]) { found.append((.card, range)) }
            }
        }
        if kinds.contains(.phone), let phone { add(.phone, phone.matches(in: text, range: whole)) }

        // Earliest first, longest first at the same start; drop anything overlapping a kept hit.
        found.sort { $0.1.lowerBound != $1.1.lowerBound ? $0.1.lowerBound < $1.1.lowerBound : $0.1.upperBound > $1.1.upperBound }
        var kept: [(PrivateKind, Range<String.Index>)] = []
        for hit in found where kept.last.map({ $0.1.upperBound <= hit.1.lowerBound }) ?? true {
            kept.append(hit)
        }
        return kept
    }

    /// Replaces each range with "•" of equal length, so the index never holds the secret.
    /// `ranges` must be sorted and non-overlapping, as `scan` returns them.
    static func mask(_ text: String, _ ranges: [Range<String.Index>]) -> String {
        var masked = ""
        var cursor = text.startIndex
        for range in ranges {
            masked += text[cursor..<range.lowerBound]
            masked += String(repeating: "•", count: text[range].count)
            cursor = range.upperBound
        }
        return masked + text[cursor...]
    }

    /// 13 to 19 digits, first digit 2 to 6 (Mastercard 2-series through Discover), Luhn valid.
    static func isCardNumber(_ candidate: Substring) -> Bool {
        let digits = candidate.compactMap(\.wholeNumberValue)
        guard (13...19).contains(digits.count), (2...6).contains(digits[0]) else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { sum, pair in
            let (i, d) = pair
            guard i % 2 == 1 else { return sum + d }
            return sum + (d * 2 > 9 ? d * 2 - 9 : d * 2)
        }
        return sum % 10 == 0
    }
}
