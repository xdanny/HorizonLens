import Foundation

public enum RedirectUnwrapper {
    private static let maximumPasses = 32

    /// Rewrites every decodable wrapper match in each pass, stopping at a fixed point
    /// or after 32 passes. Malformed matches are left untouched.
    public static func unwrap(_ input: String) -> String {
        var result = input
        for _ in 0..<maximumPasses {
            var next = rewriteSafeLinks(result)
            next = rewriteGoogle(next)
            next = rewriteClari(next)
            if next == result {
                return result
            }
            result = next
        }
        return result
    }

    public static func unwrap(_ url: URL) -> URL {
        let rewritten = unwrap(url.absoluteString)
        return URL(string: rewritten) ?? url
    }

    public static func unwrapURL(_ url: URL) -> URL? {
        let rewritten = unwrap(url.absoluteString)
        return URL(string: rewritten)
    }

    private static func rewriteSafeLinks(_ input: String) -> String {
        rewriteMatches(
            #"(?i)https://(?:[a-z0-9-]+\.)+safelinks\.protection\.outlook\.com/[^\s<>\"']+"#,
            in: input
        ) { wrapper in
            guard let target = wrappedTarget(wrapper, parameter: "url"),
                  let decoded = target.removingPercentEncoding,
                  URL(string: decoded) != nil else { return nil }
            return decoded
        }
    }

    private static func rewriteGoogle(_ input: String) -> String {
        rewriteMatches(
            #"(?i)https://(?:www\.)?google\.[a-z0-9.-]+/url\?q=[^\s<>\"']+"#,
            in: input
        ) { wrapper in
            guard let components = URLComponents(string: wrapper),
                  let host = components.host?.lowercased(),
                  isGoogleHost(host),
                  let target = wrappedTarget(wrapper, parameter: "q"),
                  let decoded = target.removingPercentEncoding,
                  URL(string: decoded) != nil else { return nil }
            return decoded
        }
    }

    private static func isGoogleHost(_ host: String) -> Bool {
        let withoutWWW = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard withoutWWW.hasPrefix("google.") else { return false }
        let suffix = withoutWWW.dropFirst("google.".count)
        let labels = suffix.split(separator: ".")
        guard (1...2).contains(labels.count), labels.allSatisfy({ $0.count >= 2 }) else {
            return false
        }
        if labels.count == 2 {
            let secondLevel = labels[0].lowercased()
            let allowed = ["com", "co", "org", "net", "ac", "gov", "edu"]
            guard allowed.contains(secondLevel) else { return false }
        }
        return true
    }

    private static func rewriteClari(_ input: String) -> String {
        rewriteMatches(
            #"(?i)https?://go\.copilot\.clari\.com/hangout/([a-z0-9]{3}-[a-z0-9]{4}-[a-z0-9]{3})/?(?=$|[\s<>\"'\)\]\},&;,]|\.(?:\s|$))"#,
            in: input
        ) { wrapper in
            guard let components = URLComponents(string: wrapper),
                  let code = components.path.split(separator: "/").last else { return nil }
            return "https://meet.google.com/\(code)"
        }
    }

    /// Returns the raw value of the first wrapper query parameter. Splitting at `&`
    /// also handles the common `&amp;` tracking-parameter spelling.
    private static func wrappedTarget(_ wrapper: String, parameter: String) -> String? {
        guard let components = URLComponents(string: wrapper), let query = components.query else {
            return nil
        }
        guard let regex = try? NSRegularExpression(
            pattern: #"(?:^|&)(?:amp;)?"# + NSRegularExpression.escapedPattern(for: parameter) + #"=([^&]*)"#
        ) else { return nil }
        let range = NSRange(query.startIndex..., in: query)
        guard let match = regex.firstMatch(in: query, range: range),
              let valueRange = Range(match.range(at: 1), in: query) else { return nil }
        return String(query[valueRange])
    }

    private static func rewriteMatches(
        _ pattern: String,
        in input: String,
        transform: (String) -> String?
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let range = NSRange(input.startIndex..., in: input)
        let matches = regex.matches(in: input, range: range)
        guard !matches.isEmpty else { return input }
        let output = NSMutableString(string: input)
        for match in matches.reversed() {
            guard let matchRange = Range(match.range, in: input) else { continue }
            let matched = String(input[matchRange])
            guard let replacement = transform(matched) else { continue }
            output.replaceCharacters(in: match.range, with: replacement)
        }
        return output as String
    }
}
