import Foundation

/// Small, deterministic HTML-to-plain-text normalizer used only for link detection.
/// It deliberately does not use TextKit or attributed-string HTML conversion.
public enum HTMLPlainText {
    public static func normalize(_ input: String) -> String {
        guard containsHTMLTag(input) else {
            // In particular, entities in plain text are not decoded without a tag.
            return input
        }

        var text = input
        text = replace(
            #"(?is)<script\b[^>]*>.*?(?:</script\s*>|$)"#,
            in: text,
            with: "\n"
        )
        text = replace(
            #"(?is)<style\b[^>]*>.*?(?:</style\s*>|$)"#,
            in: text,
            with: "\n"
        )

        let blockTags = #"(?i)</?\s*(address|article|aside|blockquote|br|dd|div|dl|dt|footer|h[1-6]|header|hr|li|main|nav|ol|p|pre|section|table|tbody|td|tfoot|th|thead|tr|ul)\b[^>]*>"#
        text = replace(blockTags, in: text, with: "\n")
        text = replace(#"(?s)<[^>]*>"#, in: text, with: "")
        text = decodeEntities(text)

        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        text = text.replacingOccurrences(of: "\r", with: "\n")
        text = text.replacingOccurrences(of: "\u{00A0}", with: " ")
        text = replace(#"[ \t]+"#, in: text, with: " ")
        text = replace(#"[ \t]+\n"#, in: text, with: "\n")
        text = replace(#"\n[ \t]+"#, in: text, with: "\n")
        text = replace(#"\n{3,}"#, in: text, with: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func stripped(_ input: String) -> String { normalize(input) }

    public static func containsHTMLTag(_ input: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)<\s*/?\s*[a-z][^>]*>"#
        ) else { return false }
        let range = NSRange(input.startIndex..., in: input)
        return regex.firstMatch(in: input, range: range) != nil
    }

    private static func decodeEntities(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"&(#(?:[xX][0-9A-Fa-f]+|[0-9]+)|[A-Za-z][A-Za-z0-9]+);"#
        ) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        let matches = regex.matches(in: input, range: range)
        var result = input
        let resultString = NSMutableString(string: result)

        for match in matches.reversed() {
            guard let scalarRange = Range(match.range(at: 1), in: input) else { continue }
            let body = String(input[scalarRange])
            var replacement: String?
            if body.hasPrefix("#") {
                let hexadecimal = body.hasPrefix("#x") || body.hasPrefix("#X")
                let digits = body.dropFirst(hexadecimal ? 2 : 1)
                let value = UInt32(digits, radix: hexadecimal ? 16 : 10)
                replacement = value.flatMap { UnicodeScalar($0) }.map { String($0) }
                if value == 0 { replacement = nil }
            } else {
                replacement = HTMLEntities.named[body]
            }
            if let replacement {
                resultString.replaceCharacters(in: match.range, with: replacement)
            }
            // Unknown, malformed, and invalid numeric entities remain verbatim.
        }
        result = resultString as String
        return result
    }

    private static func replace(_ pattern: String, in input: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(
            in: input,
            range: range,
            withTemplate: replacement
        )
    }
}
