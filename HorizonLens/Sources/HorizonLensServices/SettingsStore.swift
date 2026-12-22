@preconcurrency import Foundation
import HorizonLensCore

public struct SettingsChange: Equatable, Sendable {
    public let key: String
    public let value: String?

    public init(key: String, value: String? = nil) {
        self.key = key
        self.value = value
    }
}

private final class SettingsDefaultsSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var values: [String: Any]

    init(keys: Set<String>, defaults: UserDefaults) {
        self.defaults = defaults
        var values: [String: Any] = [:]
        for key in keys {
            values[key] = defaults.object(forKey: key) ?? NSNull()
        }
        self.values = values
    }

    func changedKeys(for keys: Set<String>) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var changed: [String] = []
        for key in keys {
            let current = defaults.object(forKey: key) ?? NSNull()
            let previous = values[key] ?? NSNull()
            if !settingsValuesEqual(previous, current) {
                changed.append(key)
            }
            values[key] = current
        }
        return changed
    }
}

private func settingsValuesEqual(_ lhs: Any?, _ rhs: Any?) -> Bool {
    if lhs == nil || rhs == nil { return lhs == nil && rhs == nil }
    if let lhs = lhs as? Data, let rhs = rhs as? Data { return lhs == rhs }
    if let lhs = lhs as? [Any], let rhs = rhs as? [Any] {
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { pair in settingsValuesEqual(pair.0, pair.1) }
    }
    if let lhs = lhs as? [String: Any], let rhs = rhs as? [String: Any] {
        guard lhs.count == rhs.count, Set(lhs.keys) == Set(rhs.keys) else { return false }
        return lhs.allSatisfy { key, value in settingsValuesEqual(value, rhs[key]) }
    }
    if let lhs = lhs as? NSObject, let rhs = rhs as? NSObject {
        return lhs.isEqual(rhs)
    }
    // UserDefaults property-list values are bridged NSObject values. Unknown
    // objects are conservatively treated as changed rather than dropping an update.
    return false
}

@MainActor
public protocol SettingsStore: AnyObject {
    func value<T>(for key: SettingsKey<T>) -> T
    func set<T>(_ value: T, for key: SettingsKey<T>)
    func remove<T>(for key: SettingsKey<T>)
    func changes(for keys: [String]) -> AsyncStream<SettingsChange>
}

public extension SettingsStore {
    func changes(for keys: [SettingsKey<some Any>]) -> AsyncStream<SettingsChange> {
        changes(for: keys.map(\.rawValue))
    }
}

/// Foundation's property-list/JSON conversion is kept here rather than leaking `Any` into the
/// domain model. RawRepresentable values retain their historical UserDefaults representation;
/// structured Codable values are stored as JSON data under the same exact key.
enum SettingsCoding {
    static func encode(_ value: Any) -> Any {
        let value = unwrapOptional(value)
        if let raw = value as? any RawRepresentable {
            let rawValue = raw.rawValue
            if isPropertyList(rawValue) { return rawValue }
        }
        if let url = value as? URL { return url.absoluteString }
        if isPropertyList(value) { return value }
        if let encodable = value as? any Encodable,
           let data = try? JSONEncoder().encode(encodable) {
            return data
        }
        return value
    }

    static func decode<T>(_ type: T.Type, from object: Any) -> T? {
        if let value = object as? T { return value }
        let data: Data?
        if let dataObject = object as? Data {
            data = dataObject
        } else {
            data = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed])
        }
        guard let data, let decodableType = type as? any Decodable.Type else { return nil }
        return try? JSONDecoder().decode(decodableType, from: data) as? T
    }

    private static func unwrapOptional(_ value: Any) -> Any {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        guard let child = mirror.children.first else { return NSNull() }
        return unwrapOptional(child.value)
    }

    private static func isPropertyList(_ value: Any) -> Bool {
        switch value {
        case is String, is Bool, is Int, is Double, is Date, is Data, is URL, is NSNumber:
            return true
        case let array as [Any]:
            return array.allSatisfy(isPropertyList)
        case let dictionary as [String: Any]:
            return dictionary.values.allSatisfy(isPropertyList)
        default:
            return false
        }
    }
}

@MainActor
public final class UserDefaultsSettingsStore: SettingsStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        registerCleanDefaults()
    }

    public func value<T>(for key: SettingsKey<T>) -> T {
        guard let object = defaults.object(forKey: key.rawValue) else { return key.defaultValue }
        return SettingsCoding.decode(T.self, from: object) ?? key.defaultValue
    }

    public func set<T>(_ value: T, for key: SettingsKey<T>) {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional && mirror.children.isEmpty {
            remove(for: key)
            return
        }
        defaults.set(SettingsCoding.encode(value), forKey: key.rawValue)
    }

    public func remove<T>(for key: SettingsKey<T>) {
        defaults.removeObject(forKey: key.rawValue)
    }

    public func changes(for keys: [String]) -> AsyncStream<SettingsChange> {
        let identifiers = Set(keys)
        let snapshot = SettingsDefaultsSnapshot(keys: identifiers, defaults: defaults)
        return AsyncStream { continuation in
            let observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil,
                queue: .main
            ) { _ in
                let changedKeys = snapshot.changedKeys(for: identifiers)
                guard !changedKeys.isEmpty else { return }
                Task { @MainActor in
                    for key in changedKeys.sorted() {
                        continuation.yield(SettingsChange(key: key))
                    }
                }
            }
            continuation.onTermination = { _ in
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    private func registerCleanDefaults() {
        register(SettingsKey.appVersion)
        register(SettingsKey.lastRevisedVersionInChangelog)
        register(SettingsKey.preferredLanguageKey)
        register(SettingsKey.createMeetingServiceUrl)
        register(SettingsKey.joinEventScript)
        register(SettingsKey.eventStartScript)
        register(SettingsKey.isInstalledFromAppStore)
        register(SettingsKey.selectedCalendarIDsByProviderMigrated)
        register(SettingsKey.onboardingCompleted)
        register(SettingsKey.hideMeetingTitle)
        register(SettingsKey.showTimelineInMenu)
        register(SettingsKey.shortenEventTitle)
        register(SettingsKey.showEventDetails)
        register(SettingsKey.showMeetingServiceIcon)
        register(SettingsKey.showEventCalendarColor)
        register(SettingsKey.showEventMaxTimeUntilEventEnabled)
        register(SettingsKey.showEventEndTime)
        register(SettingsKey.joinEventNotification)
        register(SettingsKey.endOfEventNotification)
        register(SettingsKey.fullscreenNotification)
        register(SettingsKey.fullscreenNotificationsForEventsWithoutMeetingLink)
        register(SettingsKey.automaticEventJoin)
        register(SettingsKey.runEventStartScript)
        register(SettingsKey.runJoinEventScript)
        register(SettingsKey.LaunchAtLogin__hasMigrated)
        register(SettingsKey.islandEnabled)
        register(SettingsKey.useMatteBlackRestingNotch)
        register(SettingsKey.hideRestingNotchWhenIdle)
        register(SettingsKey.showFloatingPillOnNotchlessDisplays)
        register(SettingsKey.showStatusBarTextWithIsland)
        register(SettingsKey.islandHoverToExpand)
        register(SettingsKey.islandHoverDelayMs)
        register(SettingsKey.hideIslandInFullScreen)
        register(SettingsKey.alertPresentationStyle)
        register(SettingsKey.patronageDuration)
        register(SettingsKey.statusbarEventTitleLength)
        register(SettingsKey.menuEventTitleLength)
        register(SettingsKey.showEventMaxTimeUntilEventThreshold)
        register(SettingsKey.selectedCalendarIDs)
        register(SettingsKey.processedPatronageTransactionIDs)
        register(SettingsKey.filterEventRegexes)
        register(SettingsKey.customRegexes)
        register(SettingsKey.selectedCalendarIDsByProvider)
        register(SettingsKey.providerBrowsers)
        register(SettingsKey.providerOpeningModes)
        register(SettingsKey.bookmarks)
        register(SettingsKey.browsers)
        register(SettingsKey.dismissedEvents)
        register(SettingsKey.processedEventsForFullscreenNotification)
        register(SettingsKey.processedEventsForAutoJoin)
        register(SettingsKey.processedEventsForRunScriptOnEventStart)
        register(SettingsKey.defaultBrowser)
        register(SettingsKey.browserForCreateMeeting)
        register(SettingsKey.meetBrowser)
        register(SettingsKey.zoomBrowser)
        register(SettingsKey.teamsBrowser)
        register(SettingsKey.jitsiBrowser)
        register(SettingsKey.slackBrowser)
        register(SettingsKey.joinEventScriptLocation)
        register(SettingsKey.eventStartScriptLocation)
        register(SettingsKey.eventStoreProvider)
        register(SettingsKey.showEventsForPeriod)
        register(SettingsKey.eventTitleFormat)
        register(SettingsKey.eventTimeFormat)
        register(SettingsKey.eventTitleIconFormat)
        register(SettingsKey.declinedEventsAppereance)
        register(SettingsKey.allDayEvents)
        register(SettingsKey.nonAllDayEvents)
        register(SettingsKey.showPendingEvents)
        register(SettingsKey.showTentativeEvents)
        register(SettingsKey.pastEventsAppereance)
        register(SettingsKey.personalEventsAppereance)
        register(SettingsKey.ongoingEventVisibility)
        register(SettingsKey.islandAnchorScreenMode)
        register(SettingsKey.timeFormat)
        register(SettingsKey.createMeetingService)
        register(SettingsKey.joinEventNotificationTime)
        register(SettingsKey.fullscreenNotificationTime)
        register(SettingsKey.automaticEventJoinTime)
        register(SettingsKey.eventStartScriptTime)
        register(SettingsKey.endOfEventNotificationTime)
        register(SettingsKey.notificationEventTimeAction)
    }

    private func register<T>(_ key: SettingsKey<T>) {
        let encoded = SettingsCoding.encode(key.defaultValue)
        if encoded is NSNull { return }
        defaults.register(defaults: [key.rawValue: encoded])
    }
}

@MainActor
public final class InMemorySettingsStore: SettingsStore {
    private var storage: [String: Any]
    private var changeContinuations: [String: [UUID: AsyncStream<SettingsChange>.Continuation]] = [:]

    public init(values: [String: Any] = [:]) {
        storage = values
    }

    public var values: [String: Any] { storage }

    public func value<T>(for key: SettingsKey<T>) -> T {
        guard let object = storage[key.rawValue] else { return key.defaultValue }
        return SettingsCoding.decode(T.self, from: object) ?? key.defaultValue
    }

    public func set<T>(_ value: T, for key: SettingsKey<T>) {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional && mirror.children.isEmpty {
            storage.removeValue(forKey: key.rawValue)
        } else {
            storage[key.rawValue] = value
        }
        publishChange(for: key.rawValue)
    }

    public func remove<T>(for key: SettingsKey<T>) {
        storage.removeValue(forKey: key.rawValue)
        publishChange(for: key.rawValue)
    }

    public func setRaw(_ value: Any?, for key: String) {
        storage[key] = value
        publishChange(for: key)
    }

    public func changes(for keys: [String]) -> AsyncStream<SettingsChange> {
        let identifiers = Set(keys)
        let identifier = UUID()
        return AsyncStream { [weak self] continuation in
            guard let self else {
                continuation.finish()
                return
            }
            for key in identifiers {
                changeContinuations[key, default: [:]][identifier] = continuation
            }
            let observer = self
            continuation.onTermination = { _ in
                Task { @MainActor [observer] in
                    observer.removeChangeContinuation(identifier: identifier, identifiers: identifiers)
                }
            }
        }
    }

    private func publishChange(for key: String) {
        guard let observers = changeContinuations[key] else { return }
        for continuation in observers.values {
            continuation.yield(SettingsChange(key: key))
        }
    }

    private func removeChangeContinuation(identifier: UUID, identifiers: Set<String>) {
        for key in identifiers {
            changeContinuations[key]?.removeValue(forKey: identifier)
            if changeContinuations[key]?.isEmpty == true {
                changeContinuations.removeValue(forKey: key)
            }
        }
    }
}

@MainActor
public final class SettingsMigrator {
    private let store: any SettingsStore

    public init(store: any SettingsStore) {
        self.store = store
    }

    public func run(bundleVersion: String? = nil) async {
        migrate(bundleVersion: bundleVersion)
    }

    public func migrate(bundleVersion: String? = nil) {
        migrateSelectedCalendars()
        mirrorActiveProviderSelection()
        migrateTitleVisibility()
        migrateProviderBrowsers()
        let version = bundleVersion
            ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? SettingsKey.appVersion.defaultValue
        store.set(version, for: .appVersion)
    }

    private func migrateSelectedCalendars() {
        let markerKey = SettingsKey.selectedCalendarIDsByProviderMigrated
        guard !store.value(for: markerKey) else { return }
        let provider = store.value(for: .eventStoreProvider)
        var byProvider = store.value(for: .selectedCalendarIDsByProvider)
        let legacyIDs = store.value(for: .selectedCalendarIDs)
        if byProvider[provider.rawValue] == nil {
            byProvider[provider.rawValue] = legacyIDs
        }
        store.set(byProvider, for: .selectedCalendarIDsByProvider)
        store.set(byProvider[provider.rawValue] ?? legacyIDs, for: .selectedCalendarIDs)
        store.set(true, for: markerKey)
    }

    private func mirrorActiveProviderSelection() {
        let provider = store.value(for: .eventStoreProvider)
        var byProvider = store.value(for: .selectedCalendarIDsByProvider)
        let legacyIDs = store.value(for: .selectedCalendarIDs)
        if byProvider[provider.rawValue] == nil {
            byProvider[provider.rawValue] = legacyIDs
            store.set(byProvider, for: .selectedCalendarIDsByProvider)
        }
        if let selected = byProvider[provider.rawValue] {
            store.set(selected, for: .selectedCalendarIDs)
        }
    }

    private func migrateTitleVisibility() {
        let legacyKey = SettingsKey.hideMeetingTitle
        if store.value(for: legacyKey), store.value(for: .eventTitleFormat) == .show {
            store.set(EventTitleFormat.generic, for: .eventTitleFormat)
        }
        store.set(false, for: legacyKey)
    }

    private func migrateProviderBrowsers() {
        let key = SettingsKey.providerBrowsers
        guard store.value(for: key).isEmpty else { return }
        let legacy: [(SettingsKey<Browser>, String)] = [
            (.meetBrowser, MeetingServiceID.googleMeet.rawValue),
            (.zoomBrowser, MeetingServiceID.zoom.rawValue),
            (.teamsBrowser, MeetingServiceID.microsoftTeams.rawValue),
            (.jitsiBrowser, MeetingServiceID.jitsi.rawValue),
            (.slackBrowser, MeetingServiceID.slack.rawValue)
        ]
        var result: [String: Browser] = [:]
        for (settingsKey, providerID) in legacy {
            let browser = store.value(for: settingsKey)
            if browser != .systemDefault { result[providerID] = browser }
        }
        store.set(result, for: key)
    }
}

@MainActor
public final class DismissalStore {
    private let store: any SettingsStore

    public init(store: any SettingsStore) {
        self.store = store
    }

    public var records: [ProcessedEventRecord] {
        store.value(for: .dismissedEvents)
    }

    @discardableResult
    public func dismiss(_ event: EventModel) -> ProcessedEventRecord {
        let record = ProcessedEventRecord(
            id: event.id,
            lastModifiedDate: event.lastModifiedDate,
            eventEndDate: event.endDate
        )
        var result = records.filter { $0.id != event.id }
        result.append(record)
        store.set(result, for: .dismissedEvents)
        return record
    }

    public func undismiss(eventID: String) {
        store.set(records.filter { $0.id != eventID }, for: .dismissedEvents)
    }

    public func removeAll() {
        store.set([ProcessedEventRecord](), for: .dismissedEvents)
    }

    public func reconcile(events: [EventModel], now: Date) {
        let result = EventActionPolicy.reconcileDismissals(records, events: events, now: now)
        store.set(result, for: .dismissedEvents)
    }

    public func prune(events: [EventModel], now: Date) {
        reconcile(events: events, now: now)
    }

    public func contains(eventID: String) -> Bool {
        records.contains { $0.id == eventID }
    }
}

@MainActor
public final class ProcessedActionStore {
    private let store: any SettingsStore
    private let key: SettingsKey<[ProcessedEventRecord]>

    public init(store: any SettingsStore, key: SettingsKey<[ProcessedEventRecord]>) {
        self.store = store
        self.key = key
    }

    public convenience init(store: any SettingsStore, kind: NotificationKind) {
        switch kind {
        case .fullScreen:
            self.init(store: store, key: .processedEventsForFullscreenNotification)
        case .autoJoin:
            self.init(store: store, key: .processedEventsForAutoJoin)
        case .eventStartScript:
            self.init(store: store, key: .processedEventsForRunScriptOnEventStart)
        case .start, .end:
            self.init(store: store, key: .processedEventsForAutoJoin)
        }
    }

    public var records: [ProcessedEventRecord] {
        get { store.value(for: key) }
        set { store.set(newValue, for: key) }
    }

    public func record(_ event: EventModel, now: Date) {
        let record = EventActionPolicy.processedRecord(for: event)
        records = EventActionPolicy.pruneProcessedRecords(
            records.filter { $0.id != event.id } + [record],
            now: now
        )
    }

    public func reconcile(events: [EventModel], now: Date) {
        records = EventActionPolicy.reconcileProcessedRecords(records, events: events, now: now)
    }

    public func prune(now: Date) {
        records = EventActionPolicy.pruneProcessedRecords(records, now: now)
    }

    public func prune(events: [EventModel], now: Date) {
        reconcile(events: events, now: now)
    }
}
