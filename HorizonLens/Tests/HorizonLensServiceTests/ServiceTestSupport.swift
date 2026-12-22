@preconcurrency import Foundation
@preconcurrency import Network
import AppKit
import HorizonLensCore
import HorizonLensProviders
@testable import HorizonLensServices
import UserNotifications
import XCTest

final class ServiceTestClock: Clock, @unchecked Sendable {
    var now: Date
    init(now: Date) { self.now = now }
}

@MainActor
final class ServiceLog {
    var entries: [String] = []
    func record(_ entry: String) { entries.append(entry) }
}

@MainActor
final class FakeMessageCenter: AppMessageCenter {
    var messages: [AppMessage] = []
    func present(_ message: AppMessage) async { messages.append(message) }
}

struct WorkspaceCall: Equatable, Sendable {
    let url: URL
    let destination: OpeningDestination
}

struct EmailCall: Equatable, Sendable {
    let recipients: [String]
    let subject: String
}

@MainActor
final class FakeWorkspace: WorkspaceOpening {
    var calls: [WorkspaceCall] = []
    var emailCalls: [EmailCall] = []
    var handlers: [Browser] = []
    var installedBundleIDs: Set<String> = []
    var results: [WorkspaceOpenResult] = []
    var defaultResult: WorkspaceOpenResult = .opened
    private var callWaiters: [CheckedContinuation<Void, Never>] = []
    let log: ServiceLog?

    init(log: ServiceLog? = nil) { self.log = log }

    func open(_ url: URL, destination: OpeningDestination) async -> WorkspaceOpenResult {
        calls.append(WorkspaceCall(url: url, destination: destination))
        log?.record("open:\(url.absoluteString)")
        let result = results.isEmpty ? defaultResult : results.removeFirst()
        for waiter in callWaiters { waiter.resume(returning: ()) }
        callWaiters.removeAll()
        return result
    }

    func waitForCall() async {
        if !calls.isEmpty { return }
        await withCheckedContinuation { callWaiters.append($0) }
    }

    func discoverHTTPSHandlers() -> [Browser] { handlers }
    func isApplicationInstalled(bundleID: String) -> Bool { installedBundleIDs.contains(bundleID) }

    func shareEmail(recipients: [String], subject: String) async -> Bool {
        emailCalls.append(EmailCall(recipients: recipients, subject: subject))
        return true
    }
}

@MainActor
final class FakeClipboard: MeetingClipboard {
    var value: String?
    init(value: String? = nil) { self.value = value }
    func string() -> String? { value }
}

@MainActor
final class FakeScriptRunner: ScriptRunning {
    var joinCalls: [String] = []
    var startCalls: [String] = []
    var joinError: Error?
    var startError: Error?
    let log: ServiceLog?

    init(log: ServiceLog? = nil) { self.log = log }

    func run(eventStart event: EventModel) async throws {
        startCalls.append(event.id)
        log?.record("startScript:\(event.id)")
        if let startError { throw startError }
    }

    func runJoinScript(ifConfigured event: EventModel) async throws {
        joinCalls.append(event.id)
        log?.record("joinScript:\(event.id)")
        if let joinError { throw joinError }
    }
}

struct ScriptExecutionCall: Equatable, Sendable {
    let url: URL
    let subroutine: String
    let parameters: [AppleScriptValue]
}

@MainActor
final class FakeAppleScriptTaskExecutor: AppleScriptTaskExecuting {
    var calls: [ScriptExecutionCall] = []
    var error: Error?

    func execute(scriptURL: URL, subroutine: String, parameters: [AppleScriptValue]) async throws {
        calls.append(ScriptExecutionCall(url: scriptURL, subroutine: subroutine, parameters: parameters))
        if let error { throw error }
    }
}

@MainActor
final class FakeNotificationSink: NotificationRequestSink {
    var requests: [UNNotificationRequest] = []
    var removedIdentifiers: [[String]] = []
    var addedIdentifiers: [String] = []
    var addFailureIdentifiers: Set<String> = []
    var deliveredRemovalCount = 0

    func pendingRequests() async -> [UNNotificationRequest] { requests }

    func add(_ request: UNNotificationRequest) async throws {
        addedIdentifiers.append(request.identifier)
        if addFailureIdentifiers.contains(request.identifier) {
            throw NSError(domain: "FakeNotificationSink", code: 1)
        }
        requests.removeAll { $0.identifier == request.identifier }
        requests.append(request)
    }

    func removePending(identifiers: [String]) {
        removedIdentifiers.append(identifiers)
        requests.removeAll { identifiers.contains($0.identifier) }
    }

    func removeAllDelivered() { deliveredRemovalCount += 1 }
}

@MainActor
final class ManualNotificationSleeper: NotificationSleeping {
    private var sleepCount = 0
    private var sleepCursor = 0
    private var releases: [CheckedContinuation<Void, Error>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func sleep(nanoseconds: UInt64) async throws {
        sleepCount += 1
        for waiter in waiters { waiter.resume(returning: ()) }
        waiters.removeAll()
        try await withCheckedThrowingContinuation { releases.append($0) }
    }

    func waitForSleep() async {
        if sleepCursor < sleepCount {
            sleepCursor += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func releaseAll() {
        for release in releases { release.resume() }
        releases.removeAll()
    }
}

@MainActor
final class FakeFullscreenPresenter: FullscreenPresenting {
    var eventIDs: [String] = []
    func present(event: EventModel) async { eventIDs.append(event.id) }
}

@MainActor
final class FakeLifecycleHandler: LifecycleEventHandling {
    var events: [LifecycleEvent] = []
    func handle(_ event: LifecycleEvent) async { events.append(event) }
}

@MainActor
final class FakeNetworkPathObserver: NetworkPathObserving {
    var handler: (@MainActor (NWPath.Status) -> Void)?
    var startCount = 0
    var stopCount = 0

    func start(handler: @escaping @MainActor (NWPath.Status) -> Void) {
        startCount += 1
        self.handler = handler
    }

    func stop() { stopCount += 1 }

    func emit(_ status: NWPath.Status) {
        handler?(status)
    }
}

@MainActor
final class FakePatronageStore: PatronageStore {
    var products: Set<String> = Set(PatronageProduct.allCases.map(\.rawValue))
    var purchaseResult: PatronagePurchaseResult = .unavailable
    var entitlements: [PatronageTransaction] = []
    var updates = AsyncStream<PatronageTransaction> { $0.finish() }
    var finishedIDs: [UInt64] = []
    var syncCount = 0

    func loadProducts() async throws -> Set<String> { products }
    func purchase(_ productID: String) async throws -> PatronagePurchaseResult { purchaseResult }
    func currentEntitlements() async -> [PatronageTransaction] { entitlements }
    func transactionUpdates() -> AsyncStream<PatronageTransaction> { updates }
    func finish(transactionID: UInt64) async { finishedIDs.append(transactionID) }
    func sync() async throws { syncCount += 1 }
}

enum ServiceFixtures {
    static let now = Date(timeIntervalSince1970: 1_700_000_000)

    static func event(
        id: String = "event-1",
        start: Date? = nil,
        end: Date? = nil,
        title: String? = "Planning",
        link: MeetingLink? = nil,
        eventURL: URL? = nil,
        lastModifiedDate: Date? = nil,
        attendees: [EventAttendee]? = nil,
        isAllDay: Bool = false
    ) -> EventModel {
        let start = start ?? now.addingTimeInterval(3600)
        let end = end ?? start.addingTimeInterval(1800)
        return EventModel(
            id: id,
            scriptIdentifier: "raw-\(id)",
            lastModifiedDate: lastModifiedDate,
            calendar: CalendarModel(title: "Work", id: "calendar-private", source: "Test Source"),
            title: title,
            status: .confirmed,
            participationStatus: .accepted,
            meetingLink: link,
            url: eventURL,
            startDate: start,
            endDate: end,
            isAllDay: isAllDay,
            attendees: attendees ?? [EventAttendee(
                name: "Alice",
                email: "alice@example.com",
                status: .accepted,
                isCurrentUser: true
            )]
        )
    }

    static func link(_ string: String = "https://zoom.us/j/123456", service: MeetingServiceID? = .zoom) -> MeetingLink {
        MeetingLink(service: service, url: URL(string: string)!)
    }

    static func request(_ identifier: String, title: String = "Title", category: String = "EVENT") -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "Body"
        content.categoryIdentifier = category
        content.threadIdentifier = "horizonlens"
        content.userInfo = ["eventID": "event-1"]
        return UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        )
    }
}
