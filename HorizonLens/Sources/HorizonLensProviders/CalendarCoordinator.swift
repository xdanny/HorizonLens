import Foundation
import HorizonLensCore

public enum CalendarCoordinatorState: Sendable, Equatable {
    case idle
    case scheduled
    case fetchingCalendars
    case fetchingEvents
    case publishingFresh
    case preservingStale
}

public typealias CalendarState = CalendarCoordinatorState

public enum ProviderSelectionResult: Sendable, Equatable {
    case success
    case failure(String)
    case cancelled
}

@MainActor
public protocol CalendarCoordinating: AnyObject {
    var state: CalendarCoordinatorState { get }
    func requestRefresh() async
    func changeProvider(_ id: CalendarProviderID, signOut: Bool) async -> ProviderSelectionResult
    func selectCalendar(_ id: String, selected: Bool) async
    func stop() async
}

@MainActor
public final class CalendarCoordinator: CalendarCoordinating {
    public private(set) var state: CalendarCoordinatorState = .idle
    public private(set) var activeProvider: CalendarProviderID?
    public private(set) var calendars: [CalendarModel] = []
    public private(set) var events: [EventModel] = []
    public private(set) var selectedCalendarIDs: [String] = []
    public private(set) var selectionsByProvider: [CalendarProviderID: [String]]
    public private(set) var health = ProviderHealth()
    public private(set) var isProviderChangeInProgress = false

    private var providers: [CalendarProviderID: any CalendarProvider]
    private var providerObject: (any CalendarProvider)?
    private var pendingCandidate: (any CalendarProvider)?
    private var clock: any Clock
    private var calendar: Calendar
    private var dateRange: CalendarDateRange
    private var refreshThrottle: TimeInterval
    private var phaseTimeout: TimeInterval

    private var generation: UInt64 = 0
    private var stopped = false
    private var refreshTask: Task<Void, Never>?
    private var activeDrainID: UUID?
    private var trailingRefreshRequested = false
    private var lastRefreshStart: Date?

    public init(
        providers: [CalendarProviderID: any CalendarProvider],
        initialProvider: CalendarProviderID? = nil,
        selectedCalendarIDsByProvider: [CalendarProviderID: [String]] = [:],
        clock: any Clock = LiveClock(),
        calendar: Calendar = .current,
        dateRange: CalendarDateRange = .today,
        refreshThrottle: TimeInterval = 0.2,
        phaseTimeout: TimeInterval = 120
    ) {
        self.providers = providers
        self.clock = clock
        self.calendar = calendar
        self.dateRange = dateRange
        self.refreshThrottle = refreshThrottle
        self.phaseTimeout = phaseTimeout
        self.selectionsByProvider = selectedCalendarIDsByProvider
        self.activeProvider = initialProvider
        self.providerObject = initialProvider.flatMap { providers[$0] }
        if let initialProvider {
            if selectionsByProvider[initialProvider] == nil {
                selectionsByProvider[initialProvider] = []
            }
            selectedCalendarIDs = selectionsByProvider[initialProvider] ?? []
        }
    }

    public convenience init(
        provider: any CalendarProvider,
        selectedCalendarIDs: [String] = [],
        clock: any Clock = LiveClock(),
        calendar: Calendar = .current,
        dateRange: CalendarDateRange = .today,
        refreshThrottle: TimeInterval = 0.2,
        phaseTimeout: TimeInterval = 120
    ) {
        self.init(
            providers: [provider.id: provider],
            initialProvider: provider.id,
            selectedCalendarIDsByProvider: [provider.id: selectedCalendarIDs],
            clock: clock,
            calendar: calendar,
            dateRange: dateRange,
            refreshThrottle: refreshThrottle,
            phaseTimeout: phaseTimeout
        )
    }

    public var currentGeneration: UInt64 { generation }

    public func updateDateRange(_ newRange: CalendarDateRange) {
        dateRange = newRange
    }

    public func hasProvider(_ id: CalendarProviderID) -> Bool {
        providers[id] != nil
    }

    public func requestRefresh() async {
        guard !stopped, providerObject != nil else { return }
        if let task = refreshTask {
            trailingRefreshRequested = true
            await task.value
            return
        }
        let identifier = UUID()
        activeDrainID = identifier
        let task = Task { [weak self] in
            guard let self else { return }
            await self.refreshDrain(identifier: identifier)
        }
        refreshTask = task
        await task.value
    }

    public func waitForIdle() async {
        if let task = refreshTask { await task.value }
    }

    /// Mutates the committed selection synchronously so cancellation can invalidate
    /// queued actions before any calendar refresh suspension point.
    public func applyCalendarSelection(_ id: String, selected: Bool) {
        guard let activeProvider, !id.isEmpty else { return }
        var ids = selectionsByProvider[activeProvider] ?? []
        if selected {
            if !ids.contains(id) { ids.append(id) }
        } else {
            ids.removeAll { $0 == id }
        }
        selectionsByProvider[activeProvider] = ids
        selectedCalendarIDs = ids
    }

    public func selectCalendar(_ id: String, selected: Bool) async {
        applyCalendarSelection(id, selected: selected)
        await requestRefresh()
    }

    public func changeProvider(_ id: CalendarProviderID, signOut: Bool) async -> ProviderSelectionResult {
        if activeProvider == id && !signOut {
            if isProviderChangeInProgress { return .cancelled }
            await requestRefresh()
            return .success
        }
        guard let candidate = providers[id] else { return .failure("Calendar source is unavailable") }
        isProviderChangeInProgress = true
        generation &+= 1
        let candidateGeneration = generation
        trailingRefreshRequested = false
        await cancelRefreshAndProvider()
        pendingCandidate = candidate

        if signOut, let old = providerObject as? any InteractiveCalendarProvider {
            await old.signOut()
        }

        do {
            if let interactive = candidate as? any InteractiveCalendarProvider {
                try await interactive.signIn(forcePrompt: false)
            }
            try throwIfSuperseded(candidateGeneration)
            let candidateCalendars = try await withTimeout(phaseTimeout) {
                try await candidate.fetchCalendars()
            }
            try throwIfSuperseded(candidateGeneration)
            guard !stopped else {
                isProviderChangeInProgress = false
                pendingCandidate = nil
                return .cancelled
            }

            activeProvider = id
            providerObject = candidate
            if selectionsByProvider[id] == nil { selectionsByProvider[id] = [] }
            selectedCalendarIDs = selectionsByProvider[id] ?? []
            calendars = candidateCalendars
            events = []
            health = ProviderHealth()
            state = .idle
            isProviderChangeInProgress = false
            pendingCandidate = nil
            await requestRefresh()
            return .success
        } catch {
            guard generation == candidateGeneration, !stopped else { return .cancelled }
            isProviderChangeInProgress = false
            pendingCandidate = nil
            health.failed(at: clock.now, description: Self.errorDescription(error), category: Self.healthCategory(error))
            if error is CancellationError || error is GoogleOAuthError && error as? GoogleOAuthError == .superseded {
                return .cancelled
            }
            return .failure(Self.errorDescription(error))
        }
    }

    public func stop() async {
        guard !stopped else { return }
        stopped = true
        generation &+= 1
        trailingRefreshRequested = false
        await cancelRefreshAndProvider()
        isProviderChangeInProgress = false
        state = .idle
    }

    private func refreshDrain(identifier: UUID) async {
        defer {
            let runTrailing = trailingRefreshRequested && !stopped && !Task.isCancelled
            if activeDrainID == identifier {
                activeDrainID = nil
                refreshTask = nil
            }
            if runTrailing {
                Task { [weak self] in await self?.requestRefresh() }
            }
        }
        while !stopped && !Task.isCancelled {
            await waitForThrottle()
            guard !stopped, !Task.isCancelled, providerObject != nil else { break }
            // Requests arriving during the throttle delay coalesce into this upcoming pipeline.
            trailingRefreshRequested = false
            lastRefreshStart = clock.now
            await performPipeline()
            if !trailingRefreshRequested { break }
        }
    }

    private func waitForThrottle() async {
        guard let lastRefreshStart, refreshThrottle > 0 else { return }
        let remaining = refreshThrottle - clock.now.timeIntervalSince(lastRefreshStart)
        guard remaining > 0 else { return }
        state = .scheduled
        do {
            try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
        } catch {}
    }

    private func performPipeline() async {
        guard let provider = providerObject, let providerID = activeProvider else { return }
        let pipelineGeneration = generation
        let selectedIDs = selectedCalendarIDs
        let bounds = dateRange.bounds(now: clock.now, calendar: calendar)
        health.lastAttemptedRefresh = clock.now
        state = .fetchingCalendars

        do {
            let freshCalendars = try await withTimeout(phaseTimeout) {
                try await provider.fetchCalendars()
            }
            guard isCurrent(pipelineGeneration, providerID) else { return }
            state = .fetchingEvents
            let calendarsByID = Dictionary(uniqueKeysWithValues: freshCalendars.map { ($0.id, $0) })
            // Keep placeholder models for missing IDs so EventKit's fresh revalidation can
            // distinguish a missing selection from an intentionally empty selection.
            let queryCalendars = selectedIDs.map { id in
                calendarsByID[id] ?? CalendarModel(title: "Missing calendar", id: id)
            }
            let freshEvents = try await withTimeout(phaseTimeout) {
                try await provider.fetchEvents(for: queryCalendars, from: bounds.start, to: bounds.end)
            }
            guard isCurrent(pipelineGeneration, providerID) else { return }
            state = .publishingFresh
            calendars = freshCalendars
            events = EventDeduplication.deduplicateAndSort(freshEvents)
            health.succeeded(at: clock.now)
            state = .idle
        } catch let error as EventKitMissingSelectionError {
            guard isCurrent(pipelineGeneration, providerID) else { return }
            // The fresh inventory is useful for removing missing IDs; old events remain visible.
            calendars = error.freshCalendars
            health.failed(at: clock.now, description: "A selected calendar is no longer available")
            state = .preservingStale
        } catch {
            guard isCurrent(pipelineGeneration, providerID) else { return }
            health.failed(at: clock.now, description: Self.errorDescription(error), category: Self.healthCategory(error))
            state = .preservingStale
        }
    }

    private func isCurrent(_ pipelineGeneration: UInt64, _ providerID: CalendarProviderID) -> Bool {
        !stopped && generation == pipelineGeneration && activeProvider == providerID
    }

    private func throwIfSuperseded(_ expected: UInt64) throws {
        guard generation == expected, !stopped else { throw CancellationError() }
    }

    private func cancelRefreshAndProvider() async {
        let task = refreshTask
        task?.cancel()
        trailingRefreshRequested = false
        // Detach rather than awaiting an uncooperative provider. The generation and drain IDs
        // make every late result harmless and allow the candidate to start immediately.
        refreshTask = nil
        activeDrainID = nil
        if let providerObject { await providerObject.cancelPendingOperations() }
        if let pendingCandidate {
            await pendingCandidate.cancelPendingOperations()
            self.pendingCandidate = nil
        }
    }

    private static func healthCategory(_ error: Error) -> ProviderHealth.ErrorCategory {
        if case EventKitBackendError.permissionRequired = error { return .calendarPermission }
        if case GoogleCalendarError.authenticationRequired = error { return .authentication }
        if case GoogleOAuthError.tokenRejected = error { return .authentication }
        if case GoogleOAuthError.notAuthorized = error { return .authentication }
        return .other
    }

    private static func errorDescription(_ error: Error) -> String {
        if error is CancellationError { return "Calendar refresh was cancelled" }
        if case GoogleCalendarError.authenticationRequired = error { return "Reconnect required" }
        if case GoogleCalendarError.quotaExceeded = error { return "Calendar quota exceeded" }
        if case GoogleCalendarError.forbiddenCalendar = error { return "Calendar is forbidden" }
        if case GoogleCalendarError.emptyCalendarInventory = error { return "No calendars are available" }
        if case EventKitBackendError.permissionRequired = error { return "Calendar permission required" }
        if error is EventKitMissingSelectionError { return "A selected calendar is no longer available" }
        if error is GoogleOAuthError && (error as? GoogleOAuthError == .tokenRejected || error as? GoogleOAuthError == .notAuthorized) {
            return "Reconnect required"
        }
        return "Calendar refresh is temporarily unavailable"
    }
}
