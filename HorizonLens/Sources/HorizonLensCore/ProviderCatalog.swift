import Foundation

/// Stable persistence identifier for supported market-share meeting services.
/// Unknown raw strings decode as nil so users can always fall back to custom regexes or direct URLs.
public enum MeetingServiceID: String, Codable, Hashable, Sendable, CaseIterable {
    case phone = "Phone"
    case googleMeet = "Google Meet"
    case zoom = "Zoom"
    case microsoftTeams = "Microsoft Teams"
    case ciscoWebex = "Cisco Webex"
    case facetime = "Facetime"
    case facetimeAudio = "Facetime Audio"
    case slack = "Slack"
    case discord = "Discord"
    case jitsi = "Jitsi"
    case whereby = "Whereby"
    case other = "Other"
}

public struct MeetingProvider: Hashable, Sendable {
    public let id: MeetingServiceID
    public let displayName: String
    public let iconName: String
    public let iconWidth: Double
    public let iconHeight: Double
    public let regexPattern: String?
    public let openingModes: [MeetingOpeningMode]

    public init(
        id: MeetingServiceID,
        displayName: String,
        iconName: String,
        iconWidth: Double,
        iconHeight: Double,
        regexPattern: String? = nil,
        openingModes: [MeetingOpeningMode] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.iconName = iconName
        self.iconWidth = iconWidth
        self.iconHeight = iconHeight
        self.regexPattern = regexPattern
        self.openingModes = openingModes
    }

    public var regex: String? { regexPattern }
    public var iconSize: (width: Double, height: Double) { (iconWidth, iconHeight) }
}

public typealias MeetingProviderDescriptor = MeetingProvider

public enum MeetingProviderCatalog {
    public static let providers: [MeetingProvider] = [
        MeetingProvider(
            id: .phone,
            displayName: "Phone",
            iconName: "NSTouchBarCommunicationAudioTemplate",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: nil,
            openingModes: []
        ),
        MeetingProvider(
            id: .googleMeet,
            displayName: "Google Meet",
            iconName: "google_meet_icon",
            iconWidth: 16, iconHeight: 13.2,
            regexPattern: #"https?://(?:stream\.)?meet\.google\.com/(?:_meet/|stream/)?[a-z0-9-]+"#,
            openingModes: [.meetInOne, .googleMeetPWA]
        ),
        MeetingProvider(
            id: .zoom,
            displayName: "Zoom",
            iconName: "zoom_icon",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: #"(?:https?:\/\/(?:[a-zA-Z0-9-.]+)?zoom(?:-x)?\.(?:us|com|com\.cn|de)\/(?:my|[a-z]{1,2}|webinar)\/[-a-zA-Z0-9()@:%_\+.~#?&=\\/]*|https?:\/\/(?:[a-z0-9.]+)?zoomgov\.com\/j\/[-a-zA-Z0-9()@:%_\+.~#?&=/]+|zoommtg:\/\/(?:[a-z0-9-.]+)?zoom(?:-x)?\.(?:us|com|com\.cn|de)\/join[-a-zA-Z0-9()@:%_\+.~#?&=\\/]*)"#,
            openingModes: [.zoomApp, .zoomWebApp]
        ),
        MeetingProvider(
            id: .microsoftTeams,
            displayName: "Microsoft Teams",
            iconName: "ms_teams_icon",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: #"https?://((gov\.)?teams\.microsoft\.(com|us)|teams\.live\.com)/(l/meetup-join/[a-zA-Z0-9_%\/=\-\+\.?]+(?:&[^\s]+)?|meet/\d+\?p=[A-Za-z0-9_\-]+(?:&[^\s]+)?)"#,
            openingModes: [.teamsApp]
        ),
        MeetingProvider(
            id: .ciscoWebex,
            displayName: "Cisco Webex",
            iconName: "webex_icon",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: #"https?://(?:[A-Za-z0-9-]+\.)?webex\.com(?:(?:/[-A-Za-z0-9]+/j\.php\?MTID=[A-Za-z0-9]+(?:&\S*)?)|(?:/(?:meet|join)/[A-Za-z0-9\-._@]+(?:\?\S*)?))"#,
            openingModes: []
        ),
        MeetingProvider(
            id: .facetime,
            displayName: "FaceTime",
            iconName: "facetime_icon",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: #"https://facetime\.apple\.com/join[^\s]*"#,
            openingModes: []
        ),
        MeetingProvider(
            id: .facetimeAudio,
            displayName: "FaceTime Audio",
            iconName: "facetime_icon",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: nil,
            openingModes: []
        ),
        MeetingProvider(
            id: .slack,
            displayName: "Slack",
            iconName: "slack_icon",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: #"https?://app\.slack\.com/huddle/[A-Za-z0-9./]+"#,
            openingModes: [.slackApp]
        ),
        MeetingProvider(
            id: .discord,
            displayName: "Discord",
            iconName: "discord_icon",
            iconWidth: 16, iconHeight: 12.13,
            regexPattern: #"(?:https?|discord)://(?:www\.)?(?:canary\.)?discord(?:app)?\.(?:com|gg)(?:/[^\s]*)?"#,
            openingModes: []
        ),
        MeetingProvider(
            id: .jitsi,
            displayName: "Jitsi Meet",
            iconName: "jitsi_icon",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: #"https?://meet\.jit\.si/[^\s]*"#,
            openingModes: [.jitsiApp]
        ),
        MeetingProvider(
            id: .whereby,
            displayName: "Whereby",
            iconName: "whereby_icon",
            iconWidth: 16, iconHeight: 18.0,
            regexPattern: #"https?://whereby\.com/[^\s]*"#,
            openingModes: []
        ),
        MeetingProvider(
            id: .other,
            displayName: "Other",
            iconName: "no_online_session",
            iconWidth: 16, iconHeight: 16.0,
            regexPattern: nil,
            openingModes: []
        )
    ]

    public static let byID: [MeetingServiceID: MeetingProvider] = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) })

    public static func provider(for id: MeetingServiceID) -> MeetingProvider? {
        byID[id]
    }

    public static func provider(rawValue: String) -> MeetingProvider? {
        guard let id = MeetingServiceID(rawValue: rawValue) else { return nil }
        return byID[id]
    }
}
