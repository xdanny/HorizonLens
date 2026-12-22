@preconcurrency import Foundation
import AppKit
import CoreServices
import HorizonLensCore

public enum WorkspaceOpenResult: Equatable, Sendable {
    case opened
    case failed
    case systemDefaultFallback
}

@MainActor
public protocol WorkspaceOpening: AnyObject, Sendable {
    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult
    func discoverHTTPSHandlers() -> [Browser]
    func isApplicationInstalled(bundleID: String) -> Bool
    func shareEmail(recipients: [String], subject: String) async -> Bool
}

@MainActor
public final class NSWorkspaceAdapter: WorkspaceOpening {
    private let workspace: NSWorkspace
    private let fileManager: FileManager

    public init(workspace: NSWorkspace = .shared, fileManager: FileManager = .default) {
        self.workspace = workspace
        self.fileManager = fileManager
    }

    public func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult {
        switch destination {
        case .systemDefault, .nativeScheme:
            return workspace.open(url) ? .opened : .failed
        case .application(let bundleID, let activation, let recentItems):
            return await openApplication(
                bundleID: bundleID,
                activation: activation,
                recentItems: recentItems,
                fallbackURL: nil
            )
        case .browser(let browser):
            if browser.path.isEmpty {
                return workspace.open(url) ? .opened : .failed
            }
            if browser.path.lowercased().hasSuffix(".app") {
                let result = await openApplication(
                    bundleID: nil,
                    applicationURL: URL(fileURLWithPath: browser.path),
                    activation: true,
                    recentItems: true,
                    fallbackURL: url
                )
                return result
            }
            return await openExecutable(url: url, browser: browser)
        case .executable(let path, _):
            let browser = Browser(name: URL(fileURLWithPath: path).lastPathComponent, path: path)
            return await openExecutable(url: url, browser: browser)
        }
    }

    public func discoverHTTPSHandlers() -> [Browser] {
        guard let https = URL(string: "https://example.com"),
              let applications = LSCopyApplicationURLsForURL(https as CFURL, .all)?
                .takeRetainedValue() as? [URL] else {
            return []
        }
        return applications.compactMap { applicationURL in
            let path = applicationURL.path
            guard path.lowercased().hasSuffix(".app") else { return nil }
            let discoveredName = fileManager.displayName(atPath: path)
            let name = discoveredName.isEmpty
                ? applicationURL.deletingPathExtension().lastPathComponent
                : discoveredName
            return Browser(name: name, path: path)
        }.sorted { lhs, rhs in
            let lhsName = URL(fileURLWithPath: lhs.path).lastPathComponent
            let rhsName = URL(fileURLWithPath: rhs.path).lastPathComponent
            if lhsName == rhsName { return lhs.path < rhs.path }
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        }
    }

    public func isApplicationInstalled(bundleID: String) -> Bool {
        workspace.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    public func shareEmail(recipients: [String], subject: String) async -> Bool {
        guard let service = NSSharingService(named: .composeEmail) else { return false }
        service.recipients = recipients
        service.subject = subject
        service.perform(withItems: [])
        return true
    }

    private func openApplication(
        bundleID: String? = nil,
        applicationURL: URL? = nil,
        activation: Bool,
        recentItems: Bool,
        fallbackURL: URL?
    ) async -> WorkspaceOpenResult {
        let appURL = applicationURL
            ?? (bundleID.flatMap { workspace.urlForApplication(withBundleIdentifier: $0) })
        guard let appURL else {
            if let fallbackURL { return await fallback(to: fallbackURL) }
            return .failed
        }
        let opened: Bool
        if #available(macOS 13.0, *) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = activation
            configuration.addsToRecentItems = recentItems
            do {
                try await workspace.open(appURL, configuration: configuration)
                opened = true
            } catch {
                opened = false
            }
        } else {
            // The classic open API is the safe macOS 12 fallback; it uses the normal
            // activation and recent-items behavior without deprecated option constants.
            opened = workspace.open(appURL)
        }
        if opened { return .opened }
        if let fallbackURL { return await fallback(to: fallbackURL) }
        return .failed
    }

    private func openExecutable(url: URL, browser: Browser) async -> WorkspaceOpenResult {
        guard fileManager.isExecutableFile(atPath: browser.path) else {
            return await fallback(to: url)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: browser.path)
        // Persisted browser arguments are intentionally not applied; the URL is the sole argument.
        process.arguments = [url.absoluteString]
        do {
            try process.run()
            return .opened
        } catch {
            return await fallback(to: url)
        }
    }

    private func fallback(to url: URL) async -> WorkspaceOpenResult {
        workspace.open(url) ? .systemDefaultFallback : .failed
    }
}

@MainActor
public protocol MeetingClipboard: AnyObject, Sendable {
    func string() -> String?
}

@MainActor
public final class SystemMeetingClipboard: MeetingClipboard {
    public init() {}

    public func string() -> String? {
        NSPasteboard.general.string(forType: .string)
    }
}

@MainActor
public final class SystemMeetingOpener {
    private let workspace: any WorkspaceOpening
    private let scriptRunner: (any ScriptRunning)?
    private let messageCenter: any AppMessageCenter
    private let clipboard: any MeetingClipboard
    public var settings: MeetingOpeningSettings
    public var runJoinScript: Bool
    public var customRegexes: [String]

    public init(
        workspace: (any WorkspaceOpening)? = nil,
        scriptRunner: (any ScriptRunning)? = nil,
        messageCenter: (any AppMessageCenter)? = nil,
        clipboard: (any MeetingClipboard)? = nil,
        settings: MeetingOpeningSettings = MeetingOpeningSettings(),
        runJoinScript: Bool = false,
        customRegexes: [String] = []
    ) {
        self.workspace = workspace ?? NSWorkspaceAdapter()
        self.scriptRunner = scriptRunner
        self.messageCenter = messageCenter ?? SystemAppMessageCenter()
        self.clipboard = clipboard ?? SystemMeetingClipboard()
        self.settings = settings
        self.runJoinScript = runJoinScript
        self.customRegexes = customRegexes
    }

    public func configureJoinScript(location: URL?, enabled: Bool) {
        runJoinScript = enabled
        (scriptRunner as? AppleScriptRunner)?.configureJoinScript(location: location, enabled: enabled)
    }

    @discardableResult
    public func open(
        event: EventModel,
        beforeOpen: (@MainActor () -> Bool)? = nil
    ) async -> Bool {
        let steps = MeetingOpeningPolicy.action(
            for: event,
            runJoinScript: runJoinScript,
            settings: settings
        )
        return await perform(steps, event: event, beforeOpen: beforeOpen)
    }

    public func open(link: MeetingLink) async {
        await perform(MeetingOpeningPolicy.plan(link: link, settings: settings).steps, event: nil)
    }

    public func open(bookmark: Bookmark) async {
        await open(link: MeetingLink(
            service: MeetingServiceID(rawValue: bookmark.service),
            url: bookmark.url
        ))
    }

    public func open(alternate: MeetingLinkCandidate) async {
        await open(link: MeetingLink(service: alternate.service, url: alternate.url))
    }

    public func open(eventURL: URL) async {
        let destination = browserDestination(settings.defaultBrowser)
        await perform([.open(url: eventURL, destination: destination)], event: nil)
    }

    public func openFromClipboard() async {
        await openFromClipboard(string: clipboard.string())
    }

    public func openFromClipboard(string: String?) async {
        guard let string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            await messageCenter.present(.meeting(.emptyClipboard))
            return
        }
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidate = MeetingLinkDetector.detectStandalone(text, customRegexes: customRegexes) {
            await open(alternate: candidate)
            return
        }
        guard !text.contains(where: { $0.isWhitespace }), let url = URL(string: text), url.scheme != nil else {
            await messageCenter.present(.meeting(.invalidClipboard))
            return
        }
        await open(eventURL: url)
    }

    public func createMeeting(service: CreateMeetingServices = .zoom, customURL: String? = nil) async {
        guard let plan = MeetingOpeningPolicy.creationPlan(
            service: service,
            customURL: customURL,
            settings: settings
        ) else {
            await messageCenter.present(.meeting(.invalidCreationURL))
            return
        }
        await perform(plan.steps, event: nil)
    }

    public func emailAttendees(for event: EventModel) async {
        let recipients = event.attendees.compactMap(\.email)
        _ = await workspace.shareEmail(recipients: recipients, subject: event.title ?? "")
    }

    public func openInCalendar(for event: EventModel) async {
        guard let url = event.calendarOpenURL else {
            await messageCenter.present(.meeting(.missingLink))
            return
        }
        await open(eventURL: url)
    }

    public func openFantastical(for event: EventModel) async {
        guard workspace.isApplicationInstalled(bundleID: "com.flexibits.fantastical2.mac") else {
            await messageCenter.present(.meeting(.unavailableNativeApp))
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        var components = URLComponents()
        components.scheme = "x-fantastical3"
        components.host = "show"
        components.queryItems = [
            URLQueryItem(name: "date", value: formatter.string(from: event.startDate)),
            URLQueryItem(name: "title", value: event.title ?? "")
        ]
        guard let url = components.url else {
            await messageCenter.present(.meeting(.invalidCreationURL))
            return
        }
        await perform([.open(url: url, destination: .nativeScheme)], event: nil)
    }

    public func runEventStartScript(event: EventModel) async {
        guard let scriptRunner else { return }
        do {
            try await scriptRunner.run(eventStart: event)
        } catch let error as ScriptRunnerError where error == .reported {
            // AppleScriptRunner already issued the forced alert.
        } catch {
            await messageCenter.present(.scriptFailure(error.localizedDescription))
        }
    }

    public func reportMissingMeeting() async {
        await messageCenter.present(.meeting(.missingMeeting))
    }

    @discardableResult
    private func perform(
        _ steps: [MeetingOpeningStep],
        event: EventModel?,
        beforeOpen: (@MainActor () -> Bool)? = nil
    ) async -> Bool {
        var primaryFailed = false
        var failureAlreadyReported = false

        for (index, step) in steps.enumerated() {
            switch step {
            case .runJoinScript:
                guard let event, let scriptRunner else { continue }
                do {
                    try await scriptRunner.runJoinScript(ifConfigured: event)
                } catch let error as ScriptRunnerError where error == .reported {
                    // AppleScriptRunner already issued the forced alert.
                } catch {
                    await messageCenter.present(.scriptFailure(error.localizedDescription))
                }
                // A script failure never suppresses the following URL step. The gate is
                // deliberately evaluated after that await, immediately before opening.
            case .open(let url, let destination):
                guard beforeOpen?() ?? true else { return false }
                let result = await workspace.open(url, destination: destination)
                switch result {
                case .opened:
                    // A successful primary open is terminal: do not report or fall back.
                    return true
                case .systemDefaultFallback:
                    await messageCenter.present(.meeting(.browserUnavailable))
                    return true
                case .failed:
                    primaryFailed = true
                    let nextIsReport: Bool
                    if index + 1 < steps.count {
                        if case .report = steps[index + 1] {
                            nextIsReport = true
                        } else {
                            nextIsReport = false
                        }
                    } else {
                        nextIsReport = false
                    }
                    if !nextIsReport {
                        await messageCenter.present(.meeting(failureMessage(for: destination)))
                        failureAlreadyReported = true
                    }
                }
            case .report(let message):
                if primaryFailed && failureAlreadyReported { continue }
                // Standalone reports (for example missingLink) still need to be shown.
                await messageCenter.present(.meeting(message))
                failureAlreadyReported = true
            case .fallback(let url, let destination):
                guard primaryFailed else { continue }
                guard beforeOpen?() ?? true else { return false }
                let result = await workspace.open(url, destination: destination)
                switch result {
                case .opened:
                    return true
                case .systemDefaultFallback:
                    await messageCenter.present(.meeting(.browserUnavailable))
                    return true
                case .failed:
                    await messageCenter.present(.meeting(failureMessage(for: destination)))
                    return false
                }
            }
        }
        return false
    }

    private func failureMessage(for destination: OpeningDestination) -> MeetingOpeningMessage {
        if case .nativeScheme = destination { return .unavailableNativeApp }
        return .browserUnavailable
    }

    private func browserDestination(_ browser: Browser) -> OpeningDestination {
        browser.path.isEmpty ? .systemDefault : .browser(browser)
    }
}

@MainActor
public final class BrowserManager {
    private let store: any SettingsStore
    private let workspace: any WorkspaceOpening

    public init(store: any SettingsStore, workspace: (any WorkspaceOpening)? = nil) {
        self.store = store
        self.workspace = workspace ?? NSWorkspaceAdapter()
    }

    public func discoverInstalled() {
        guard store.value(for: .browsers).isEmpty else { return }
        store.set(Self.sorted(workspace.discoverHTTPSHandlers()), for: .browsers)
    }

    /// Explicitly merge every currently installed HTTPS handler. This is separate from
    /// `discoverInstalled`, which preserves the first-setup-only behavior at launch.
    public func addAllDiscovered() {
        var browsers = store.value(for: .browsers)
        for discovered in workspace.discoverHTTPSHandlers() {
            browsers.removeAll { $0.name == discovered.name }
            browsers.append(discovered)
        }
        store.set(Self.sorted(browsers), for: .browsers)
    }

    public func add(_ browser: Browser) throws {
        guard !browser.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !browser.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BrowserManagerError.invalidBrowser
        }
        var browsers = store.value(for: .browsers).filter { $0.name != browser.name }
        browsers.append(browser)
        store.set(Self.sorted(browsers), for: .browsers)
    }

    public func replace(_ browser: Browser) throws {
        try add(browser)
    }

    public func delete(named name: String) {
        store.set(store.value(for: .browsers).filter { $0.name != name }, for: .browsers)
    }

    public func pickerOptions(current: Browser? = nil) -> [Browser] {
        var result: [Browser] = [.systemDefault]
        result.append(contentsOf: store.value(for: .browsers))
        if let current { result.append(current) }
        var seen = Set<String>()
        return result.filter { seen.insert($0.path + "|" + $0.name).inserted }
    }

    private static func sorted(_ browsers: [Browser]) -> [Browser] {
        browsers.sorted { lhs, rhs in
            let lhsName = URL(fileURLWithPath: lhs.path).lastPathComponent
            let rhsName = URL(fileURLWithPath: rhs.path).lastPathComponent
            if lhsName == rhsName { return lhs.path < rhs.path }
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        }
    }
}

public enum BrowserManagerError: Error, Equatable, Sendable {
    case invalidBrowser
}

extension BrowserManagerError: LocalizedError {
    public var errorDescription: String? {
        "Browser name and application path must both be nonempty."
    }
}
