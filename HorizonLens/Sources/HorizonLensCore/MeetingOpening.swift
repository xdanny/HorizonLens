import Foundation

public enum OpeningDestination: Equatable, Sendable {
    case systemDefault
    case browser(Browser)
    case nativeScheme
    case application(bundleID: String, activation: Bool, recentItems: Bool)
    case executable(path: String, arguments: [String])
}

public enum MeetingOpeningMessage: Equatable, Sendable {
    case missingMeeting
    case missingLink
    case unavailableNativeApp
    case browserUnavailable
    case emptyClipboard
    case invalidClipboard
    case invalidCreationURL
}

public enum MeetingOpeningStep: Equatable, Sendable {
    case runJoinScript(eventID: String)
    case open(url: URL, destination: OpeningDestination)
    case fallback(url: URL, destination: OpeningDestination)
    case report(message: MeetingOpeningMessage)
}

public typealias MeetingOpeningAction = MeetingOpeningStep

public struct MeetingOpeningPlan: Equatable, Sendable {
    public let steps: [MeetingOpeningStep]

    public init(steps: [MeetingOpeningStep]) {
        self.steps = steps
    }
}

public struct MeetingCreationPlan: Equatable, Sendable {
    public let service: CreateMeetingServices
    public let url: URL
    public let steps: [MeetingOpeningStep]

    public init(service: CreateMeetingServices, url: URL, steps: [MeetingOpeningStep]) {
        self.service = service
        self.url = url
        self.steps = steps
    }
}

public struct MeetingOpeningEvent: Sendable {
    public let id: String
    public let primaryLink: MeetingLink?
    public let eventURL: URL?

    public init(id: String, primaryLink: MeetingLink? = nil, eventURL: URL? = nil) {
        self.id = id
        self.primaryLink = primaryLink
        self.eventURL = eventURL
    }
}

public struct MeetingOpeningSettings: Sendable {
    public var explicitBrowser: Browser?
    public var providerBrowsers: [String: Browser]
    public var defaultBrowser: Browser
    public var providerOpeningModes: [String: MeetingOpeningMode]
    public var providerOpeningModeRawValues: [String: String]
    public var createMeetingBrowser: Browser
    public var chromePWAInstalled: Bool

    public init(
        explicitBrowser: Browser? = nil,
        providerBrowsers: [String: Browser] = [:],
        defaultBrowser: Browser = .systemDefault,
        providerOpeningModes: [String: MeetingOpeningMode] = [:],
        providerOpeningModeRawValues: [String: String] = [:],
        createMeetingBrowser: Browser = .systemDefault,
        chromePWAInstalled: Bool = false
    ) {
        self.explicitBrowser = explicitBrowser
        self.providerBrowsers = providerBrowsers
        self.defaultBrowser = defaultBrowser
        self.providerOpeningModes = providerOpeningModes
        self.providerOpeningModeRawValues = providerOpeningModeRawValues
        self.createMeetingBrowser = createMeetingBrowser
        self.chromePWAInstalled = chromePWAInstalled
    }
}

public enum MeetingOpeningPolicy {
    public static func resolveBrowser(
        explicit: Browser?,
        providerID: MeetingServiceID?,
        settings: MeetingOpeningSettings
    ) -> Browser {
        if let explicit { return explicit }
        if let providerID, let browser = settings.providerBrowsers[providerID.rawValue] {
            return browser
        }
        return settings.defaultBrowser
    }

    /// Join-event planning. A script is the first step only for a primary meeting link;
    /// direct event-URL fallback and direct-link plans never run it.
    public static func action(
        for event: MeetingOpeningEvent,
        runJoinScript: Bool,
        settings: MeetingOpeningSettings = MeetingOpeningSettings()
    ) -> [MeetingOpeningStep] {
        if let link = event.primaryLink {
            var steps: [MeetingOpeningStep] = []
            if runJoinScript {
                steps.append(.runJoinScript(eventID: event.id))
            }
            steps.append(contentsOf: plan(link: link, settings: settings).steps)
            return steps
        }
        if let eventURL = event.eventURL {
            return [.open(url: eventURL, destination: destination(for: settings.defaultBrowser))]
        }
        return [.report(message: .missingLink)]
    }

    public static func action(
        for event: EventModel,
        runJoinScript: Bool,
        settings: MeetingOpeningSettings = MeetingOpeningSettings()
    ) -> [MeetingOpeningStep] {
        action(
            for: MeetingOpeningEvent(id: event.id, primaryLink: event.meetingLink, eventURL: event.url),
            runJoinScript: runJoinScript,
            settings: settings
        )
    }

    public static func plan(
        link: MeetingLink,
        settings: MeetingOpeningSettings = MeetingOpeningSettings()
    ) -> MeetingOpeningPlan {
        let url = link.url
        let service = link.service
        let browser = resolveBrowser(explicit: settings.explicitBrowser, providerID: service, settings: settings)
        let destination = destination(for: browser)
        let mode = openingMode(for: service, settings: settings)

        switch service {
        case .zoom:
            return MeetingOpeningPlan(steps: zoomSteps(url: url, mode: mode, browser: destination))
        case .microsoftTeams:
            if mode == .teamsApp, let native = replacingScheme(url, with: "msteams") {
                return MeetingOpeningPlan(steps: [
                    .open(url: native, destination: .nativeScheme),
                    .report(message: .unavailableNativeApp),
                    .fallback(url: url, destination: .systemDefault)
                ])
            }
        case .jitsi:
            if mode == .jitsiApp, let native = replacingScheme(url, with: "jitsi-meet") {
                return MeetingOpeningPlan(steps: [
                    .open(url: native, destination: .nativeScheme),
                    .report(message: .unavailableNativeApp),
                    .fallback(url: url, destination: .systemDefault)
                ])
            }
        case .googleMeet:
            if mode == .meetInOne, let native = meetInOneURL(url) {
                return MeetingOpeningPlan(steps: [.open(url: native, destination: .nativeScheme)])
            }
            if mode == .googleMeetPWA {
                return MeetingOpeningPlan(steps: googleMeetPWASteps(
                    url: url,
                    browser: destination,
                    chromePWAInstalled: settings.chromePWAInstalled
                ))
            }
        case .slack:
            if mode == .slackApp, let native = slackHuddleURL(url) {
                return MeetingOpeningPlan(steps: [
                    .open(url: native, destination: .nativeScheme),
                    .fallback(url: url, destination: .systemDefault)
                ])
            }
        case .facetime:
            if let native = URL(string: "facetime://" + url.absoluteString) {
                return MeetingOpeningPlan(steps: [.open(url: native, destination: .nativeScheme)])
            }
        case .facetimeAudio:
            if let native = URL(string: "facetime-audio://" + url.absoluteString) {
                return MeetingOpeningPlan(steps: [.open(url: native, destination: .nativeScheme)])
            }
        case .phone:
            if let native = URL(string: "tel://" + url.absoluteString) {
                return MeetingOpeningPlan(steps: [.open(url: native, destination: .nativeScheme)])
            }
        default:
            break
        }
        return MeetingOpeningPlan(steps: [.open(url: url, destination: destination)])
    }

    public static func creationURL(
        service: CreateMeetingServices,
        customURL: String? = nil
    ) -> URL? {
        switch service {
        case .ask:
            return nil
        case .googleMeet:
            return URL(string: "https://meet.google.com/new")
        case .zoom:
            return URL(string: "https://zoom.us/start?confno=123456789&zc=0")
        case .microsoftTeams:
            return URL(string: "https://teams.microsoft.com/l/meeting/new?subject=")
        case .googleCalendar:
            return URL(string: "https://calendar.google.com/calendar/u/0/r/eventedit")
        case .outlookLive:
            return URL(string: "https://outlook.live.com/calendar/0/action/compose")
        case .outlookOffice365:
            return URL(string: "https://outlook.office365.com/calendar/0/action/compose")
        case .customURL:
            guard let customURL else { return nil }
            let trimmed = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  let components = URLComponents(string: trimmed),
                  let scheme = components.scheme?.lowercased(),
                  ["http", "https"].contains(scheme),
                  let host = components.host,
                  !host.isEmpty,
                  host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  let url = components.url else { return nil }
            return url
        }
    }

    public static func creationPlan(
        service: CreateMeetingServices,
        customURL: String? = nil,
        settings: MeetingOpeningSettings = MeetingOpeningSettings()
    ) -> MeetingCreationPlan? {
        guard let url = creationURL(service: service, customURL: customURL) else { return nil }
        let destination = destination(for: settings.createMeetingBrowser)
        return MeetingCreationPlan(
            service: service,
            url: url,
            steps: [.open(url: url, destination: destination)]
        )
    }

    public static func zoomWebAppURL(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(),
              (components.scheme?.lowercased() == "https"),
              isZoomHost(host),
              let id = zoomMeetingID(path: components.path),
              id.count >= 6 else { return nil }
        var result = URLComponents()
        result.scheme = "https"
        result.host = "app.zoom.us"
        result.path = "/wc/\(id)/start"
        result.query = components.query
        // The original fragment is deliberately not carried into the web-app URL.
        result.fragment = nil
        return result.url
    }

    public static func slackHuddleURL(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.host?.lowercased() == "app.slack.com",
              let parts = pathParts(components.path),
              parts.count == 2 else { return nil }
        var result = URLComponents()
        result.scheme = "slack"
        result.host = "join-huddle"
        result.queryItems = [
            URLQueryItem(name: "team", value: parts[0]),
            URLQueryItem(name: "id", value: parts[1])
        ]
        return result.url
    }

    private static func destination(for browser: Browser) -> OpeningDestination {
        browser.path.isEmpty ? .systemDefault : .browser(browser)
    }

    private static func openingMode(
        for service: MeetingServiceID?,
        settings: MeetingOpeningSettings
    ) -> MeetingOpeningMode? {
        guard let service, let descriptor = MeetingProviderCatalog.provider(for: service) else { return nil }
        let raw = settings.providerOpeningModeRawValues[service.rawValue]
            ?? settings.providerOpeningModes[service.rawValue]?.rawValue
        guard let raw, let mode = MeetingOpeningMode(rawValue: raw), descriptor.openingModes.contains(mode) else {
            return nil
        }
        return mode
    }

    private static func zoomSteps(
        url: URL,
        mode: MeetingOpeningMode?,
        browser: OpeningDestination
    ) -> [MeetingOpeningStep] {
        if url.scheme?.lowercased() == "zoommtg" {
            guard let fallback = zoomHTTPSFallback(url) else {
                return [.open(url: url, destination: browser)]
            }
            return [
                .open(url: url, destination: .nativeScheme),
                .fallback(url: fallback, destination: .systemDefault)
            ]
        }
        if isPersonalZoomURL(url) {
            return [.open(url: url, destination: .systemDefault)]
        }
        if mode == .zoomApp, let native = zoomAppURL(url) {
            return [
                .open(url: native, destination: .nativeScheme),
                .fallback(url: url, destination: .systemDefault)
            ]
        }
        if mode == .zoomWebApp || mode == nil {
            if let web = zoomWebAppURL(url) {
                return [.open(url: web, destination: browser)]
            }
        }
        return [.open(url: url, destination: browser)]
    }

    private static func isPersonalZoomURL(_ url: URL) -> Bool {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path else { return false }
        return path == "/my" || path.hasPrefix("/my/")
    }

    public static func zoomAppURL(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(), isZoomHost(host),
              components.path.contains("/j/") else { return nil }
        var rewritten = url.absoluteString.replacingOccurrences(of: "?", with: "&")
        rewritten = rewritten.replacingOccurrences(of: "/j/", with: "/join?confno=")
        guard var result = URLComponents(string: rewritten) else { return nil }
        result.scheme = "zoommtg"
        return result.url
    }

    public static func zoomHTTPSFallback(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased(), isZoomHost(host),
              components.path == "/join" || components.path.hasPrefix("/join/") else { return nil }
        var items = components.queryItems ?? []
        guard let conferenceIndex = items.firstIndex(where: { $0.name == "confno" }),
              let conference = items[conferenceIndex].value, !conference.isEmpty else { return nil }
        items.remove(at: conferenceIndex)
        components.scheme = "https"
        components.path = "/j/\(conference)"
        components.queryItems = items
        return components.url
    }

    private static func zoomMeetingID(path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2,
              parts[0] == "j",
              !parts[1].isEmpty,
              parts[1].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return String(parts[1])
    }

    private static func isZoomHost(_ host: String) -> Bool {
        let suffixes = ["zoom.us", "zoom.com", "zoom.com.cn", "zoom.de", "zoom-x.us", "zoom-x.com", "zoom-x.com.cn", "zoom-x.de", "zoomgov.com"]
        return suffixes.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    public static func replacingScheme(_ url: URL, with scheme: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = scheme
        return components.url
    }

    public static func teamsAppURL(_ url: URL) -> URL? {
        replacingScheme(url, with: "msteams")
    }

    public static func jitsiAppURL(_ url: URL) -> URL? {
        replacingScheme(url, with: "jitsi-meet")
    }

    public static func meetInOneURL(_ url: URL) -> URL? {
        URL(string: "meetinone://url=" + url.absoluteString)
    }

    public static func faceTimeURL(_ url: URL) -> URL? {
        URL(string: "facetime://" + url.absoluteString)
    }

    public static func faceTimeAudioURL(_ url: URL) -> URL? {
        URL(string: "facetime-audio://" + url.absoluteString)
    }

    public static func phoneURL(_ url: URL) -> URL? {
        URL(string: "tel://" + url.absoluteString)
    }

    private static func googleMeetPWASteps(
        url: URL,
        browser: OpeningDestination,
        chromePWAInstalled: Bool
    ) -> [MeetingOpeningStep] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "meet.google.com",
              isGoogleMeetPath(components.path) else {
            return [.open(url: url, destination: browser)]
        }
        guard chromePWAInstalled else {
            return [.open(url: url, destination: browser)]
        }
        return [
            .open(url: url, destination: .application(
                bundleID: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
                activation: true,
                recentItems: false
            )),
            .fallback(url: url, destination: browser)
        ]
    }

    private static func isGoogleMeetPath(_ path: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"^/(?:_meet/)?[a-z-]+$"#) else { return false }
        let range = NSRange(path.startIndex..., in: path)
        guard let match = regex.firstMatch(in: path, range: range) else { return false }
        return match.range.length == (path as NSString).length
    }

    private static func pathParts(_ path: String) -> [String]? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 3, parts[0] == "huddle", !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        return [parts[1], parts[2]]
    }
}
