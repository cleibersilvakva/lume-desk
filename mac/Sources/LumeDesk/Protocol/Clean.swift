import Foundation

public enum TextCleaner {
    private static let htmlTagRegex = try! NSRegularExpression(pattern: "<[^>]+>")
    private static let whitespaceRegex = try! NSRegularExpression(pattern: "[\\t\\r\\n]+")
    private static let entityRegex = try! NSRegularExpression(pattern: "&(#x[0-9A-Fa-f]+|#[0-9]+|[A-Za-z][A-Za-z0-9]+);")

    private static let namedEntities: [String: String] = [
        "amp": "&",
        "lt": "<",
        "gt": ">",
        "quot": "\"",
        "apos": "'",
        "nbsp": "\u{00A0}",
        "ndash": "\u{2013}",
        "mdash": "\u{2014}",
        "hellip": "\u{2026}",
        "lsquo": "\u{2018}",
        "rsquo": "\u{2019}",
        "ldquo": "\u{201C}",
        "rdquo": "\u{201D}",
        "middot": "\u{00B7}",
        "deg": "\u{00B0}"
    ]

    /// Strips HTML tags, decodes HTML entities, replaces runs of tabs/newlines with a single space,
    /// trims whitespace, and truncates to `limit` Unicode scalars (appending `…` if truncated).
    public static func clean(_ input: String, limit: Int) -> String {
        guard limit > 0 else { return "" }

        let nsInput = input as NSString
        let noTags = htmlTagRegex.stringByReplacingMatches(
            in: input,
            range: NSRange(location: 0, length: nsInput.length),
            withTemplate: ""
        )

        let unescaped = decodeHTMLEntities(noTags)

        let nsUnescaped = unescaped as NSString
        let collapsed = whitespaceRegex.stringByReplacingMatches(
            in: unescaped,
            range: NSRange(location: 0, length: nsUnescaped.length),
            withTemplate: " "
        )
        let trimmed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)

        let scalars = trimmed.unicodeScalars
        if scalars.count <= limit {
            return trimmed
        }
        if limit == 1 {
            return "\u{2026}"
        }
        let endIndex = scalars.index(scalars.startIndex, offsetBy: limit - 1)
        return String(scalars[..<endIndex]) + "\u{2026}"
    }

    public static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let ns = text as NSString
        let matches = entityRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var result = ""
        result.reserveCapacity(text.count)
        var cursor = 0

        for match in matches {
            let fullRange = match.range
            if fullRange.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }
            let token = ns.substring(with: match.range(at: 1))
            if let replacement = resolveEntity(token) {
                result += replacement
            } else {
                result += ns.substring(with: fullRange)
            }
            cursor = fullRange.location + fullRange.length
        }

        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    private static func resolveEntity(_ token: String) -> String? {
        if token.hasPrefix("#x") || token.hasPrefix("#X") {
            let hex = String(token.dropFirst(2))
            if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return nil
        }
        if token.hasPrefix("#") {
            let dec = String(token.dropFirst(1))
            if let code = UInt32(dec, radix: 10), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return nil
        }
        return namedEntities[token] ?? namedEntities[token.lowercased()]
    }
}

public func clean(_ s: String, limit: Int) -> String {
    TextCleaner.clean(s, limit: limit)
}
