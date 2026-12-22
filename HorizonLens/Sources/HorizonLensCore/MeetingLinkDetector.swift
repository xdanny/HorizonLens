import Foundation

public enum MeetingLinkDetector {
    public static func allCandidates(
        conferenceURL: URL? = nil,
        location: String? = nil,
        eventURL: URL? = nil,
        notes: String? = nil,
        calendarEmail: String? = nil,
        currentUserEmail: String? = nil,
        customRegexes: [String] = []
    ) -> [MeetingLinkCandidate] {
        let cleanedConference = conferenceURL.map(RedirectUnwrapper.unwrap)
        let cleanedEventURL = eventURL.map(RedirectUnwrapper.unwrap)
        let cleanedLocation = location.map(RedirectUnwrapper.unwrap)
        let cleanedNotes = notes.map(RedirectUnwrapper.unwrap)

        var candidates: [MeetingLinkCandidate] = []
        if let value = cleanedConference?.absoluteString {
            candidates.append(contentsOf: scanBuiltIn(value, source: .providerConferenceData))
        }
        if let value = cleanedEventURL?.absoluteString {
            candidates.append(contentsOf: scanBuiltIn(value, source: .eventURL))
        }
        if let value = cleanedLocation {
            candidates.append(contentsOf: scanBuiltIn(value, source: .location))
        }
        if let value = cleanedNotes {
            candidates.append(contentsOf: scanBuiltIn(value, source: .notes))
            let stripped = HTMLPlainText.normalize(value)
            if stripped != value {
                candidates.append(contentsOf: scanBuiltIn(stripped, source: .strippedHTMLNotes))
            }
        }

        let combined = [
            cleanedLocation ?? "",
            cleanedEventURL?.absoluteString ?? "",
            cleanedNotes ?? ""
        ].joined(separator: "\n")
        candidates.append(contentsOf: customCandidates(combined, patterns: customRegexes))

        let canonicalized = candidates.map { candidate in
            guard isGoogleMeetURL(candidate.url) else { return candidate }
            let url = canonicalizeGoogleMeet(
                candidate.url,
                currentUserEmail: currentUserEmail,
                calendarEmail: calendarEmail
            )
            return MeetingLinkCandidate(
                url: url,
                service: candidate.service,
                source: candidate.source,
                matchLocation: candidate.matchLocation
            )
        }
        return rankAndDeduplicate(canonicalized)
    }

    /// Standalone/clipboard detection intentionally tries custom expressions before
    /// built-ins, unlike event-field collection where custom expressions are last.
    public static func standaloneCandidates(
        _ text: String,
        customRegexes: [String] = []
    ) -> [MeetingLinkCandidate] {
        let cleaned = RedirectUnwrapper.unwrap(text)
        let custom = customCandidates(cleaned, patterns: customRegexes)
        let builtIn = rankAndDeduplicate(scanBuiltIn(cleaned, source: .notes))
        var result: [MeetingLinkCandidate] = []
        var seenURLs: Set<String> = []
        for candidate in custom + builtIn where seenURLs.insert(candidate.url.absoluteString).inserted {
            result.append(candidate)
        }
        return result
    }

    public static func detectStandalone(
        _ text: String,
        customRegexes: [String] = []
    ) -> MeetingLinkCandidate? {
        standaloneCandidates(text, customRegexes: customRegexes).first
    }

    public static func canonicalizeGoogleMeet(
        _ url: URL,
        currentUserEmail: String?,
        calendarEmail: String? = nil
    ) -> URL {
        guard isGoogleMeetURL(url),
              let account = nonempty(currentUserEmail) ?? nonempty(calendarEmail) else {
            return url
        }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "authuser" }
        items.append(URLQueryItem(name: "authuser", value: normalizedGoogleAccount(account)))
        components.queryItems = items
        return components.url ?? url
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func isGoogleMeetURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "meet.google.com"
    }

    private static func normalizedGoogleAccount(_ email: String) -> String {
        guard let at = email.lastIndex(of: "@") else { return email }
        let local = String(email[..<at])
        let domain = String(email[email.index(after: at)...])
        let loweredDomain = domain.lowercased()
        guard loweredDomain == "gmail.com" || loweredDomain == "googlemail.com",
              let plus = local.firstIndex(of: "+") else {
            return email
        }
        return String(local[..<plus]) + "@" + domain
    }

    private static let builtInExpressions: [MeetingServiceID: NSRegularExpression] = {
        var expressions: [MeetingServiceID: NSRegularExpression] = [:]
        for provider in MeetingProviderCatalog.providers {
            guard let pattern = provider.regexPattern else { continue }
            // Built-in expressions are programmer-owned immutable catalog data.
            expressions[provider.id] = try! NSRegularExpression(pattern: pattern)
        }
        return expressions
    }()

    private static func scanBuiltIn(_ text: String, source: MeetingLinkSource) -> [MeetingLinkCandidate] {
        guard text.contains("://") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var result: [MeetingLinkCandidate] = []

        for provider in MeetingProviderCatalog.providers {
            guard let regex = builtInExpressions[provider.id] else { continue }
            for match in regex.matches(in: text, range: range) {
                guard let matchRange = candidateRange(for: text, match: match, provider: provider) else { continue }
                let substring = String(text[matchRange])
                guard substring.contains("://"), let url = URL(string: substring), url.scheme != nil else {
                    continue
                }
                result.append(MeetingLinkCandidate(
                    url: url,
                    service: provider.id,
                    source: source,
                    matchLocation: match.range.location
                ))
            }
        }
        return result
    }

    /// The normative Meet expression ends at the meeting code. Keep a following
    /// query/fragment as part of the candidate so FR-083 can preserve it.
    private static func candidateRange(
        for text: String,
        match: NSTextCheckingResult,
        provider: MeetingProvider
    ) -> Range<String.Index>? {
        guard let base = Range(match.range, in: text) else { return nil }
        guard provider.id == .googleMeet else { return base }
        var end = base.upperBound
        guard end < text.endIndex, text[end] == "?" || text[end] == "#" else { return base }
        while end < text.endIndex {
            let character = text[end]
            if character.isWhitespace || "<>\"'".contains(character) { break }
            end = text.index(after: end)
        }
        return base.lowerBound..<end
    }

    private static func customCandidates(_ text: String, patterns: [String]) -> [MeetingLinkCandidate] {
        let range = NSRange(text.startIndex..., in: text)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: range) {
                guard let matchRange = Range(match.range, in: text) else { continue }
                let substring = String(text[matchRange])
                guard let url = URL(string: substring), url.scheme != nil else { continue }
                return [MeetingLinkCandidate(
                    url: url,
                    service: .other,
                    source: .customRegex,
                    matchLocation: match.range.location
                )]
            }
        }
        return []
    }

    private static func rankAndDeduplicate(_ candidates: [MeetingLinkCandidate]) -> [MeetingLinkCandidate] {
        guard !candidates.isEmpty else { return [] }
        let ranked = candidates.sorted { lhs, rhs in
            if lhs.source != rhs.source {
                return lhs.source.rawValue > rhs.source.rawValue
            }
            let lhsTier = serviceTier(lhs.service)
            let rhsTier = serviceTier(rhs.service)
            if lhsTier != rhsTier {
                return lhsTier < rhsTier
            }
            let lhsPosition = earliestPosition(for: lhs, in: candidates)
            let rhsPosition = earliestPosition(for: rhs, in: candidates)
            if lhsPosition != rhsPosition {
                return lhsPosition < rhsPosition
            }
            if lhs.service == rhs.service {
                let lhsLength = lhs.url.absoluteString.count
                let rhsLength = rhs.url.absoluteString.count
                if lhsLength != rhsLength {
                    return lhsLength > rhsLength
                }
            }
            let lhsURL = lhs.url.absoluteString
            let rhsURL = rhs.url.absoluteString
            if lhsURL != rhsURL {
                return lhsURL < rhsURL
            }
            let lhsService = lhs.service?.rawValue ?? ""
            let rhsService = rhs.service?.rawValue ?? ""
            if lhsService != rhsService {
                return lhsService < rhsService
            }
            return lhs.matchLocation < rhs.matchLocation
        }

        var result: [MeetingLinkCandidate] = []
        var seenURLs: Set<String> = []
        for candidate in ranked where seenURLs.insert(candidate.url.absoluteString).inserted {
            result.append(candidate)
        }
        return result
    }

    private static func earliestPosition(for candidate: MeetingLinkCandidate, in candidates: [MeetingLinkCandidate]) -> Int {
        candidates.filter {
            $0.source == candidate.source && $0.service == candidate.service
        }.map(\.matchLocation).min() ?? candidate.matchLocation
    }

    private static func serviceTier(_ service: MeetingServiceID?) -> Int {
        guard let service else { return 3 }
        switch service {
        case .other:
            return 2
        default:
            return 0
        }
    }
}
