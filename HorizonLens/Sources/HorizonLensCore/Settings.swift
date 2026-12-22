import Foundation

public enum EventStoreProvider: String, Codable, Hashable, Sendable, CaseIterable {
    case macOSEventKit = "MacOS Calendar App"
    case googleCalendar = "Google Calendar API"
}

public enum ShowEventsForPeriod: String, Codable, Hashable, Sendable, CaseIterable {
    case today = "today"
    case today_n_tomorrow = "today_n_tomorrow"
}

public enum EventTitleFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case show = "show"
    case generic = "generic"
    case dot = "dot"
    case none = "none"
}

public enum EventTimeFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case show = "show"
    case show_under_title = "show_under_title"
    case hide = "hide"
}

public enum EventTitleIconFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case none = "none"
    case iconCalendar = "iconCalendar"
    case appIcon = "AppIcon"
    case msTeamsIcon = "ms_teams_icon"
    case noOnlineSession = "no_online_session"
}

public enum DeclinedEventsAppereance: String, Codable, Hashable, Sendable, CaseIterable {
    case strikethrough = "strikethrough"
    case show_inactive = "show_inactive"
    case hide = "hide"
}

public enum AlldayEventsAppereance: String, Codable, Hashable, Sendable, CaseIterable {
    case show = "show"
    case show_with_meeting_link_only = "show_with_meeting_link_only"
    case hide = "hide"
}

public enum NonAlldayEventsAppereance: String, Codable, Hashable, Sendable, CaseIterable {
    case show = "show"
    case show_inactive_without_meeting_link = "show_inactive_without_meeting_link"
    case hide_without_meeting_link = "hide_without_meeting_link"
}

public enum PendingEventsAppereance: String, Codable, Hashable, Sendable, CaseIterable {
    case show = "show"
    case show_underlined = "show_underlined"
    case show_inactive = "show_inactive"
    case hide = "hide"
}

public enum TentativeEventsAppereance: String, Codable, Hashable, Sendable, CaseIterable {
    case show = "show"
    case show_underlined = "show_underlined"
    case show_inactive = "show_inactive"
    case hide = "hide"
}

public enum PastEventsAppereance: String, Codable, Hashable, Sendable, CaseIterable {
    case show_active = "show_active"
    case show_inactive = "show_inactive"
    case hide = "hide"
}

public typealias PersonalEventsAppereance = PastEventsAppereance

public enum OngoingEventVisibility: String, Codable, Hashable, Sendable, CaseIterable {
    case hideImmediateAfter = "hideImmediateAfter"
    case showTenMinAfter = "showTenMinAfter"
    case showTenMinBeforeNext = "showTenMinBeforeNext"
}

public enum TimeFormat: String, Codable, Hashable, Sendable, CaseIterable {
    case twelveHour = "12-hour"
    case military = "24-hour"
}

public enum IslandAnchorScreenMode: String, Codable, Hashable, Sendable, CaseIterable {
    case active = "active"
    case builtIn = "built-in"
    case primary = "primary"
}

public enum AlertPresentationStyle: String, Codable, Hashable, Sendable, CaseIterable {
    case island = "island"
    case fullscreen = "fullscreen"

    public var displayName: String {
        switch self {
        case .island: return "Liquid Glass Island"
        case .fullscreen: return "Full-Screen Overlay"
        }
    }
}

public enum CreateMeetingServices: String, Codable, Hashable, Sendable, CaseIterable {
    case ask = "Ask"
    case googleMeet = "Google Meet"
    case zoom = "Zoom"
    case microsoftTeams = "Microsoft Teams"
    case googleCalendar = "Google Calendar"
    case outlookLive = "Outlook Live"
    case outlookOffice365 = "Outlook Office365"
    case customURL = "Custom url"

    /// Concrete services offered when prompting the user to pick a meeting service.
    public static let quickPickServices: [CreateMeetingServices] = [
        .googleMeet,
        .zoom,
        .microsoftTeams,
        .googleCalendar,
        .outlookLive,
        .outlookOffice365
    ]
}

public enum AppLanguage: String, Codable, Hashable, Sendable, CaseIterable {
    case system = ""
    case english = "en"
    case ukrainian = "uk"
    case croatian = "hr"
    case german = "de"
    case french = "fr"
    case czech = "cs"
    case norwegianBokmal = "nb-NO"
    case japanese = "ja"
    case polish = "pl"
    case hebrew = "he"
    case turkish = "tr"
    case italian = "it"
    case portugueseBrazil = "pt-BR"
    case spanish = "es"
    case slovak = "sk"
    case dutch = "nl"
}

public enum TimeBeforeEvent: Int, Codable, Hashable, Sendable, CaseIterable {
    case atStart = 5
    case minuteBefore = 60
    case threeMinuteBefore = 180
    case fiveMinuteBefore = 300

    public var seconds: Int { rawValue }
}

public enum TimeBeforeEventEnd: Int, Codable, Hashable, Sendable, CaseIterable {
    case atEnd = 5
    case minuteBefore = 60
    case threeMinuteBefore = 180
    case fiveMinuteBefore = 300

    public var seconds: Int { rawValue }
}

public enum NotificationEventTimeAction: String, Codable, Hashable, Sendable, CaseIterable {
    case snoozeUntilStart = "SNOOZE_UNTIL_START_TIME"
    case snooze5Minutes = "SNOOZE_FOR_5_MIN"
    case snooze10Minutes = "SNOOZE_FOR_10_MIN"
    case snooze15Minutes = "SNOOZE_FOR_15_MIN"
    case snooze30Minutes = "SNOOZE_FOR_30_MIN"

    public var seconds: Int? {
        switch self {
        case .snoozeUntilStart: return nil
        case .snooze5Minutes: return 300
        case .snooze10Minutes: return 600
        case .snooze15Minutes: return 900
        case .snooze30Minutes: return 1800
        }
    }
}

/// Typed UserDefaults metadata. `rawValue` is the persistence key and `defaultValue`
/// is the clean-install default.
public struct SettingsKey<Value> {
    public let rawValue: String
    public let defaultValue: Value

    public init(rawValue: String, defaultValue: Value) {
        self.rawValue = rawValue
        self.defaultValue = defaultValue
    }
}

extension SettingsKey: Sendable where Value: Sendable {}
extension SettingsKey: Equatable where Value: Equatable {
    public static func == (lhs: SettingsKey<Value>, rhs: SettingsKey<Value>) -> Bool {
        lhs.rawValue == rhs.rawValue && lhs.defaultValue == rhs.defaultValue
    }
}
extension SettingsKey: Hashable where Value: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
        hasher.combine(defaultValue)
    }
}

extension SettingsKey where Value == String {
    public static let appVersion = SettingsKey(rawValue: "appVersion", defaultValue: "2.0.5")
    public static let lastRevisedVersionInChangelog = SettingsKey(rawValue: "lastRevisedVersionInChangelog", defaultValue: "4.2.0")
    public static let preferredLanguage = SettingsKey(rawValue: "preferredLanguage", defaultValue: "")
    public static let createMeetingServiceUrl = SettingsKey(rawValue: "createMeetingServiceUrl", defaultValue: "")
    public static let joinEventScript = SettingsKey(rawValue: "joinEventScript", defaultValue: "preferences_advanced_apple_script_placeholder")
    public static let eventStartScript = SettingsKey(rawValue: "eventStartScript", defaultValue: "meetingStart")
}

extension SettingsKey where Value == Bool {
    public static let isInstalledFromAppStore = SettingsKey(rawValue: "isInstalledFromAppStore", defaultValue: false)
    public static let selectedCalendarIDsByProviderMigrated = SettingsKey(rawValue: "selectedCalendarIDsByProviderMigrated", defaultValue: false)
    public static let onboardingCompleted = SettingsKey(rawValue: "onboardingCompleted", defaultValue: false)
    public static let hideMeetingTitle = SettingsKey(rawValue: "hideMeetingTitle", defaultValue: false)
    public static let showTimelineInMenu = SettingsKey(rawValue: "showTimelineInMenu", defaultValue: true)
    public static let shortenEventTitle = SettingsKey(rawValue: "shortenEventTitle", defaultValue: true)
    public static let showEventDetails = SettingsKey(rawValue: "showEventDetails", defaultValue: false)
    public static let showMeetingServiceIcon = SettingsKey(rawValue: "showMeetingServiceIcon", defaultValue: true)
    public static let showEventCalendarColor = SettingsKey(rawValue: "showEventCalendarColor", defaultValue: true)
    public static let showEventMaxTimeUntilEventEnabled = SettingsKey(rawValue: "showEventMaxTimeUntilEventEnabled", defaultValue: false)
    public static let showEventEndTime = SettingsKey(rawValue: "showEventEndTime", defaultValue: true)
    public static let joinEventNotification = SettingsKey(rawValue: "joinEventNotification", defaultValue: true)
    public static let endOfEventNotification = SettingsKey(rawValue: "endOfEventNotification", defaultValue: true)
    public static let fullscreenNotification = SettingsKey(rawValue: "fullscreenNotification", defaultValue: false)
    public static let fullscreenNotificationsForEventsWithoutMeetingLink = SettingsKey(rawValue: "fullscreenNotificationsForEventsWithoutMeetingLink", defaultValue: false)
    public static let automaticEventJoin = SettingsKey(rawValue: "automaticEventJoin", defaultValue: false)
    public static let runEventStartScript = SettingsKey(rawValue: "runEventStartScript", defaultValue: false)
    public static let runJoinEventScript = SettingsKey(rawValue: "runJoinEventScript", defaultValue: false)
    public static let LaunchAtLogin__hasMigrated = SettingsKey(rawValue: "LaunchAtLogin__hasMigrated", defaultValue: false)
    public static let islandEnabled = SettingsKey(rawValue: "islandEnabled", defaultValue: true)
    public static let useMatteBlackRestingNotch = SettingsKey(rawValue: "useMatteBlackRestingNotch", defaultValue: true)
    public static let hideRestingNotchWhenIdle = SettingsKey(rawValue: "hideRestingNotchWhenIdle", defaultValue: true)
    public static let showFloatingPillOnNotchlessDisplays = SettingsKey(rawValue: "showFloatingPillOnNotchlessDisplays", defaultValue: false)
    public static let showStatusBarTextWithIsland = SettingsKey(rawValue: "showStatusBarTextWithIsland", defaultValue: false)
    public static let islandHoverToExpand = SettingsKey(rawValue: "islandHoverToExpand", defaultValue: true)
    public static let hideIslandInFullScreen = SettingsKey(rawValue: "hideIslandInFullScreen", defaultValue: true)
}

extension SettingsKey where Value == Int {
    public static let patronageDuration = SettingsKey(rawValue: "patronageDuration", defaultValue: 0)
    public static let statusbarEventTitleLength = SettingsKey(rawValue: "statusbarEventTitleLength", defaultValue: 55)
    public static let menuEventTitleLength = SettingsKey(rawValue: "menuEventTitleLength", defaultValue: 50)
    public static let showEventMaxTimeUntilEventThreshold = SettingsKey(rawValue: "showEventMaxTimeUntilEventThreshold", defaultValue: 60)
    public static let islandHoverDelayMs = SettingsKey(rawValue: "islandHoverDelayMs", defaultValue: 180)
}

extension SettingsKey where Value == IslandAnchorScreenMode {
    public static let islandAnchorScreenMode = SettingsKey(rawValue: "islandAnchorScreenMode", defaultValue: .active)
}

extension SettingsKey where Value == AlertPresentationStyle {
    public static let alertPresentationStyle = SettingsKey(rawValue: "alertPresentationStyle", defaultValue: .island)
}

extension SettingsKey where Value == [String] {
    public static let selectedCalendarIDs = SettingsKey(rawValue: "selectedCalendarIDs", defaultValue: [])
    public static let processedPatronageTransactionIDs = SettingsKey(rawValue: "processedPatronageTransactionIDs", defaultValue: [])
    public static let filterEventRegexes = SettingsKey(rawValue: "filterEventRegexes", defaultValue: [])
    public static let customRegexes = SettingsKey(rawValue: "customRegexes", defaultValue: [])
}

extension SettingsKey where Value == [String: [String]] {
    public static let selectedCalendarIDsByProvider = SettingsKey(rawValue: "selectedCalendarIDsByProvider", defaultValue: [:])
}

extension SettingsKey where Value == [String: Browser] {
    public static let providerBrowsers = SettingsKey(rawValue: "providerBrowsers", defaultValue: [:])
}

extension SettingsKey where Value == [String: String] {
    public static let providerOpeningModes = SettingsKey(rawValue: "providerOpeningModes", defaultValue: [:])
}

extension SettingsKey where Value == [Bookmark] {
    public static let bookmarks = SettingsKey(rawValue: "bookmarks", defaultValue: [])
}

extension SettingsKey where Value == [Browser] {
    public static let browsers = SettingsKey(rawValue: "browsers", defaultValue: [])
}

extension SettingsKey where Value == [ProcessedEventRecord] {
    public static let dismissedEvents = SettingsKey(rawValue: "dismissedEvents", defaultValue: [])
    public static let processedEventsForFullscreenNotification = SettingsKey(rawValue: "processedEventsForFullscreenNotification", defaultValue: [])
    public static let processedEventsForAutoJoin = SettingsKey(rawValue: "processedEventsForAutoJoin", defaultValue: [])
    public static let processedEventsForRunScriptOnEventStart = SettingsKey(rawValue: "processedEventsForRunScriptOnEventStart", defaultValue: [])
}

extension SettingsKey where Value == Browser {
    public static let defaultBrowser = SettingsKey(rawValue: "defaultBrowser", defaultValue: .systemDefault)
    public static let browserForCreateMeeting = SettingsKey(rawValue: "browserForCreateMeeting", defaultValue: .systemDefault)
    public static let meetBrowser = SettingsKey(rawValue: "meetBrowser", defaultValue: .systemDefault)
    public static let zoomBrowser = SettingsKey(rawValue: "zoomBrowser", defaultValue: .systemDefault)
    public static let teamsBrowser = SettingsKey(rawValue: "teamsBrowser", defaultValue: .systemDefault)
    public static let jitsiBrowser = SettingsKey(rawValue: "jitsiBrowser", defaultValue: .systemDefault)
    public static let slackBrowser = SettingsKey(rawValue: "slackBrowser", defaultValue: .systemDefault)
}

extension SettingsKey where Value == URL? {
    public static let joinEventScriptLocation = SettingsKey(rawValue: "joinEventScriptLocation", defaultValue: nil)
    public static let eventStartScriptLocation = SettingsKey(rawValue: "eventStartScriptLocation", defaultValue: nil)
}

extension SettingsKey where Value == EventStoreProvider {
    public static let eventStoreProvider = SettingsKey(rawValue: "eventStoreProvider", defaultValue: .macOSEventKit)
}

extension SettingsKey where Value == ShowEventsForPeriod {
    public static let showEventsForPeriod = SettingsKey(rawValue: "showEventsForPeriod", defaultValue: .today)
}

extension SettingsKey where Value == AppLanguage {
    public static let preferredLanguage = SettingsKey(rawValue: "preferredLanguage", defaultValue: .system)
    public static let preferredLanguageKey = preferredLanguage
}

extension SettingsKey where Value == EventTitleFormat {
    public static let eventTitleFormat = SettingsKey(rawValue: "eventTitleFormat", defaultValue: .show)
}

extension SettingsKey where Value == EventTimeFormat {
    public static let eventTimeFormat = SettingsKey(rawValue: "eventTimeFormat", defaultValue: .show)
}

extension SettingsKey where Value == EventTitleIconFormat {
    public static let eventTitleIconFormat = SettingsKey(rawValue: "eventTitleIconFormat", defaultValue: .noOnlineSession)
}

extension SettingsKey where Value == DeclinedEventsAppereance {
    public static let declinedEventsAppereance = SettingsKey(rawValue: "declinedEventsAppereance", defaultValue: .strikethrough)
}

extension SettingsKey where Value == AlldayEventsAppereance {
    public static let allDayEvents = SettingsKey(rawValue: "allDayEvents", defaultValue: .show)
}

extension SettingsKey where Value == NonAlldayEventsAppereance {
    public static let nonAllDayEvents = SettingsKey(rawValue: "nonAllDayEvents", defaultValue: .show)
}

extension SettingsKey where Value == PendingEventsAppereance {
    public static let showPendingEvents = SettingsKey(rawValue: "showPendingEvents", defaultValue: .show)
}

extension SettingsKey where Value == TentativeEventsAppereance {
    public static let showTentativeEvents = SettingsKey(rawValue: "showTentativeEvents", defaultValue: .show)
}

extension SettingsKey where Value == PastEventsAppereance {
    public static let pastEventsAppereance = SettingsKey(rawValue: "pastEventsAppereance", defaultValue: .show_inactive)
    public static let personalEventsAppereance = SettingsKey(rawValue: "personalEventsAppereance", defaultValue: .show_active)
}

extension SettingsKey where Value == OngoingEventVisibility {
    public static let ongoingEventVisibility = SettingsKey(rawValue: "ongoingEventVisibility", defaultValue: .showTenMinBeforeNext)
}

extension SettingsKey where Value == TimeFormat {
    public static let timeFormat = SettingsKey(rawValue: "timeFormat", defaultValue: .military)
}

extension SettingsKey where Value == CreateMeetingServices {
    public static let createMeetingService = SettingsKey(rawValue: "createMeetingService", defaultValue: .ask)
}

extension SettingsKey where Value == TimeBeforeEvent {
    public static let joinEventNotificationTime = SettingsKey(rawValue: "joinEventNotificationTime", defaultValue: .atStart)
    public static let fullscreenNotificationTime = SettingsKey(rawValue: "fullscreenNotificationTime", defaultValue: .atStart)
    public static let automaticEventJoinTime = SettingsKey(rawValue: "automaticEventJoinTime", defaultValue: .atStart)
    public static let eventStartScriptTime = SettingsKey(rawValue: "eventStartScriptTime", defaultValue: .atStart)
}

extension SettingsKey where Value == TimeBeforeEventEnd {
    public static let endOfEventNotificationTime = SettingsKey(rawValue: "endOfEventNotificationTime", defaultValue: .atEnd)
}

extension SettingsKey where Value == NotificationEventTimeAction {
    public static let notificationEventTimeAction = SettingsKey(rawValue: "notificationEventTimeAction", defaultValue: .snoozeUntilStart)
}

// User-facing names are kept separate from persistence values. Raw values are stable
// identifiers and must never be rendered in settings or onboarding controls.
extension EventStoreProvider {
    public var displayName: String {
        switch self {
        case .macOSEventKit: return "macOS Calendar"
        case .googleCalendar: return "Google Calendar"
        }
    }
}

extension ShowEventsForPeriod {
    public var displayName: String {
        switch self {
        case .today: return "Today"
        case .today_n_tomorrow: return "Today and tomorrow"
        }
    }
}

extension EventTitleFormat {
    public var displayName: String {
        switch self {
        case .show: return "Show meeting title"
        case .generic: return "Use generic title"
        case .dot: return "Show a dot"
        case .none: return "Hide meeting title"
        }
    }
}

extension EventTimeFormat {
    public var displayName: String {
        switch self {
        case .show: return "Show time"
        case .show_under_title: return "Show time under title"
        case .hide: return "Hide time"
        }
    }
}

extension EventTitleIconFormat {
    public var displayName: String {
        switch self {
        case .none: return "No icon"
        case .iconCalendar: return "Calendar icon"
        case .appIcon: return "App icon"
        case .msTeamsIcon: return "Meeting service icon"
        case .noOnlineSession: return "No online session icon"
        }
    }
}

extension DeclinedEventsAppereance {
    public var displayName: String {
        switch self {
        case .strikethrough: return "Strikethrough"
        case .show_inactive: return "Show inactive events"
        case .hide: return "Hide declined events"
        }
    }
}

extension AlldayEventsAppereance {
    public var displayName: String {
        switch self {
        case .show: return "Show all-day events"
        case .show_with_meeting_link_only: return "Show all-day events with meeting links"
        case .hide: return "Hide all-day events"
        }
    }
}

extension NonAlldayEventsAppereance {
    public var displayName: String {
        switch self {
        case .show: return "Show non-all-day events"
        case .show_inactive_without_meeting_link: return "Show inactive events without meeting links"
        case .hide_without_meeting_link: return "Hide events without meeting links"
        }
    }
}

extension PendingEventsAppereance {
    public var displayName: String {
        switch self {
        case .show: return "Show pending events"
        case .show_underlined: return "Show pending events underlined"
        case .show_inactive: return "Show inactive pending events"
        case .hide: return "Hide pending events"
        }
    }
}

extension TentativeEventsAppereance {
    public var displayName: String {
        switch self {
        case .show: return "Show tentative events"
        case .show_underlined: return "Show tentative events underlined"
        case .show_inactive: return "Show inactive tentative events"
        case .hide: return "Hide tentative events"
        }
    }
}

extension PastEventsAppereance {
    public var displayName: String {
        switch self {
        case .show_active: return "Show active past events"
        case .show_inactive: return "Show inactive past events"
        case .hide: return "Hide past events"
        }
    }
}

extension OngoingEventVisibility {
    public var displayName: String {
        switch self {
        case .hideImmediateAfter: return "Hide immediately after"
        case .showTenMinAfter: return "Show 10 minutes after"
        case .showTenMinBeforeNext: return "Show 10 minutes before next"
        }
    }
}

extension TimeFormat {
    public var displayName: String {
        switch self {
        case .twelveHour: return "12-hour"
        case .military: return "24-hour"
        }
    }
}

extension IslandAnchorScreenMode {
    public var displayName: String {
        switch self {
        case .active: return "Active Display"
        case .builtIn: return "Built-in Display"
        case .primary: return "Primary Display"
        }
    }
}

extension CreateMeetingServices {
    public var displayName: String {
        switch self {
        case .ask: return "Ask every time"
        case .googleMeet: return "Google Meet"
        case .zoom: return "Zoom"
        case .microsoftTeams: return "Microsoft Teams"
        case .googleCalendar: return "Google Calendar"
        case .outlookLive: return "Outlook Live"
        case .outlookOffice365: return "Outlook Office 365"
        case .customURL: return "Custom URL"
        }
    }
}

extension AppLanguage {
    public var displayName: String {
        switch self {
        case .system: return "System"
        case .english: return "English"
        case .ukrainian: return "Ukrainian"
        case .croatian: return "Croatian"
        case .german: return "German"
        case .french: return "French"
        case .czech: return "Czech"
        case .norwegianBokmal: return "Norwegian Bokmål"
        case .japanese: return "Japanese"
        case .polish: return "Polish"
        case .hebrew: return "Hebrew"
        case .turkish: return "Turkish"
        case .italian: return "Italian"
        case .portugueseBrazil: return "Portuguese (Brazil)"
        case .spanish: return "Spanish"
        case .slovak: return "Slovak"
        case .dutch: return "Dutch"
        }
    }
}

extension TimeBeforeEvent {
    public var displayName: String {
        switch self {
        case .atStart: return "5 seconds before"
        case .minuteBefore: return "1 minute before"
        case .threeMinuteBefore: return "3 minutes before"
        case .fiveMinuteBefore: return "5 minutes before"
        }
    }
}

extension TimeBeforeEventEnd {
    public var displayName: String {
        switch self {
        case .atEnd: return "5 seconds before end"
        case .minuteBefore: return "1 minute before end"
        case .threeMinuteBefore: return "3 minutes before end"
        case .fiveMinuteBefore: return "5 minutes before end"
        }
    }
}

extension NotificationEventTimeAction {
    public var displayName: String {
        switch self {
        case .snoozeUntilStart: return "Snooze until start"
        case .snooze5Minutes: return "Snooze for 5 minutes"
        case .snooze10Minutes: return "Snooze for 10 minutes"
        case .snooze15Minutes: return "Snooze for 15 minutes"
        case .snooze30Minutes: return "Snooze for 30 minutes"
        }
    }
}

public enum KeyboardShortcutSettingsKey {
    public static let createMeeting = "KeyboardShortcuts_createMeetingShortcut"
    public static let openMenu = "KeyboardShortcuts_openMenuShortcut"
    public static let joinEvent = "KeyboardShortcuts_joinEventShortcut"
    public static let openClipboard = "KeyboardShortcuts_openClipboardShortcut"
    public static let toggleMeetingTitleVisibility = "KeyboardShortcuts_toggleMeetingTitleVisibilityShortcut"
}
