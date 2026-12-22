@preconcurrency import Foundation
@preconcurrency import ServiceManagement
import HorizonLensCore

public enum LoginItemError: Error, Equatable, Sendable {
    case unavailable
    case registrationFailed
}

@MainActor
public protocol LoginItemManaging: AnyObject {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) async throws
}

@MainActor
public final class SystemLoginItemManager: LoginItemManaging {
    private let bundleID: String
    private let store: (any SettingsStore)?
    private var legacyEnabled = false

    public init(
        bundleID: String = Bundle.main.bundleIdentifier ?? "com.horizonlens.app",
        store: (any SettingsStore)? = nil
    ) {
        self.bundleID = bundleID
        self.store = store
    }

    public var isEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return legacyEnabled
    }

    public func setEnabled(_ enabled: Bool) async throws {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try await SMAppService.mainApp.unregister()
                }
            } catch {
                throw LoginItemError.registrationFailed
            }
        } else {
            // macOS 12 has no SMAppService. The signed-helper entry point is deliberately
            // isolated here so a missing/unsigned helper fails closed instead of crashing.
            guard let helper = Self.legacySetEnabled else { throw LoginItemError.unavailable }
            guard helper(bundleID + "-LaunchAtLoginHelper", enabled) else {
                throw LoginItemError.registrationFailed
            }
            legacyEnabled = enabled
            store?.set(true, for: .LaunchAtLogin__hasMigrated)
        }
    }

    private static var legacySetEnabled: ((String, Bool) -> Bool)? {
        // Resolve the old C entry point only on the macOS 12 path. This avoids calling a
        // deprecated Swift API while retaining the signed-helper fallback when it is present.
        guard let symbol = dlsym(dlopen(nil, RTLD_LAZY), "SMLoginItemSetEnabled") else { return nil }
        typealias Function = @convention(c) (CFString, UInt8) -> UInt8
        let function = unsafeBitCast(symbol, to: Function.self)
        return { label, enabled in function(label as CFString, enabled ? 1 : 0) != 0 }
    }
}

public struct DiagnosticsReportInput: Sendable {
    public var appName: String
    public var appVersion: String
    public var build: String
    public var osVersion: String
    public var provider: String
    public var health: ProviderHealth
    public var selectedCalendarCount: Int
    public var totalCalendarCount: Int
    public var visibleEventCount: Int
    public var calendarIDs: [String]
    public var calendarPermissionRequired: Bool
    public var notificationPermission: String
    public var googlePermissionRequired: Bool
    public var eventStartScriptExists: Bool
    public var joinScriptExists: Bool
    public var appStoreInstalled: Bool
    public var additionalText: String

    public init(
        appName: String = "HorizonLens",
        appVersion: String = "",
        build: String = "",
        osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
        provider: String = "",
        health: ProviderHealth = ProviderHealth(isStale: false, authRequired: false, calendarPermissionRequired: false),
        selectedCalendarCount: Int = 0,
        totalCalendarCount: Int = 0,
        visibleEventCount: Int = 0,
        calendarIDs: [String] = [],
        calendarPermissionRequired: Bool = false,
        notificationPermission: String = "unknown",
        googlePermissionRequired: Bool = false,
        eventStartScriptExists: Bool = false,
        joinScriptExists: Bool = false,
        appStoreInstalled: Bool = false,
        additionalText: String = ""
    ) {
        self.appName = appName
        self.appVersion = appVersion
        self.build = build
        self.osVersion = osVersion
        self.provider = provider
        self.health = health
        self.selectedCalendarCount = selectedCalendarCount
        self.totalCalendarCount = totalCalendarCount
        self.visibleEventCount = visibleEventCount
        self.calendarIDs = calendarIDs
        self.calendarPermissionRequired = calendarPermissionRequired
        self.notificationPermission = notificationPermission
        self.googlePermissionRequired = googlePermissionRequired
        self.eventStartScriptExists = eventStartScriptExists
        self.joinScriptExists = joinScriptExists
        self.appStoreInstalled = appStoreInstalled
        self.additionalText = additionalText
    }
}

public enum DiagnosticsReportBuilder {
    public static func currentReport(input: DiagnosticsReportInput) -> String {
        build(input: input)
    }

    public static func build(input: DiagnosticsReportInput) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let lastSuccess = input.health.lastSuccessfulRefresh.map(formatter.string) ?? "never"
        let lastAttempt = input.health.lastAttemptedRefresh.map(formatter.string) ?? "never"
        let lines = [
            "HorizonLens Diagnostics",
            "App: \(redact(input.appName))",
            "Version: \(redact(input.appVersion))",
            "Build: \(redact(input.build))",
            "macOS: \(redact(input.osVersion))",
            "Provider: \(redact(input.provider))",
            "Stale: \(input.health.isStale)",
            "Auth required: \(input.health.authRequired || input.googlePermissionRequired)",
            "Calendar permission required: \(input.calendarPermissionRequired || input.health.calendarPermissionRequired)",
            "Notification permission: \(redact(input.notificationPermission))",
            "Selected calendars: \(input.selectedCalendarCount)",
            "Total calendars: \(input.totalCalendarCount)",
            "Visible events: \(input.visibleEventCount)",
            "Last successful refresh: \(lastSuccess)",
            "Last attempted refresh: \(lastAttempt)",
            "Error: \(redact(input.health.lastErrorDescription ?? "none", calendarIDs: input.calendarIDs))",
            "Event-start script exists: \(input.eventStartScriptExists)",
            "Join script exists: \(input.joinScriptExists)",
            "App Store installation: \(input.appStoreInstalled)",
            "Additional: \(redact(input.additionalText, calendarIDs: input.calendarIDs))"
        ]
        return lines.joined(separator: "\n")
    }

    /// Redacts URLs and Google calendar identifiers before any report text is copied or logged.
    public static func redact(_ text: String, calendarIDs: [String] = []) -> String {
        var result = text
        for identifier in calendarIDs + currentGoogleCalendarIDs(in: text) {
            result = result.replacingOccurrences(of: identifier, with: "[redacted-calendar-id]")
        }
        result = replacing(pattern: #"https?://[^\s]+"#, in: result, with: "[redacted-url]")
        result = replacing(pattern: #"ical://[^\s]+"#, in: result, with: "[redacted-url]")
        result = replacing(pattern: #"file://[^\s]+"#, in: result, with: "[redacted-url]")
        result = replacing(
            pattern: #"[A-Za-z0-9._%+#-]+@group(?:\.[A-Za-z0-9-]+)*\.calendar\.google\.com"#,
            in: result,
            with: "[redacted-calendar-id]"
        )
        return result
    }

    private static func currentGoogleCalendarIDs(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"[A-Za-z0-9._%+#-]+@group(?:\.[A-Za-z0-9-]+)*\.calendar\.google\.com"#,
            options: [.caseInsensitive]
        ) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return String(text[range])
        }
    }

    private static func replacing(pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }
}
