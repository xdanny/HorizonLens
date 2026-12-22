@preconcurrency import EventKit
@preconcurrency import Foundation
@preconcurrency import Network
import AppKit
import HorizonLensCore

public enum LifecycleEvent: String, Equatable, Sendable {
    case screenLocked
    case screenUnlocked
    case wake
    case calendarDayChanged
    case clockOrTimezoneChanged
    case networkBecameUsable
    case calendarStoreChanged
}

@MainActor
public protocol LifecycleEventHandling: AnyObject {
    func handle(_ event: LifecycleEvent) async
}

@MainActor
public protocol NetworkPathObserving: AnyObject {
    func start(handler: @escaping @MainActor (NWPath.Status) -> Void)
    func stop()
}

@MainActor
public final class NWPathMonitorAdapter: NetworkPathObserving {
    private var monitor: NWPathMonitor?

    public init(monitor: NWPathMonitor? = nil) {
        self.monitor = monitor
    }

    public func start(handler: @escaping @MainActor (NWPath.Status) -> Void) {
        let monitor = self.monitor ?? NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.handle(path.status, handler: handler)
            }
        }
        monitor.start(queue: .main)
    }

    public func stop() {
        monitor?.cancel()
        monitor = nil
    }

    private func handle(_ status: NWPath.Status, handler: @escaping @MainActor (NWPath.Status) -> Void) {
        handler(status)
    }
}

@MainActor
public final class LifecycleObserver {
    public var screenIsLocked: Bool { screenLock.isScreenLocked }
    private let screenLock: InMemoryScreenLockState
    private let handler: any LifecycleEventHandling
    private let clock: any Clock
    private let coalescingInterval: TimeInterval
    private let network: any NetworkPathObserving
    private var generation: UInt64 = 0
    private var stopped = false
    private var lastCalendarDay: Date?
    private var lastNetworkStatus: NWPath.Status?
    private var lastNetworkRefresh: Date?
    private var trailingNetworkTask: Task<Void, Never>?
    private var observationTokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    public init(
        handler: any LifecycleEventHandling,
        screenLock: InMemoryScreenLockState = InMemoryScreenLockState(),
        clock: any Clock = LiveClock(),
        reachabilityCoalescingInterval: TimeInterval = 60,
        network: (any NetworkPathObserving)? = nil
    ) {
        self.handler = handler
        self.screenLock = screenLock
        self.clock = clock
        self.coalescingInterval = max(0, reachabilityCoalescingInterval)
        self.network = network ?? NWPathMonitorAdapter()
    }

    public func start() {
        stopped = false
        generation &+= 1
        removeObservers()
        observe(NSWorkspace.sessionDidResignActiveNotification, center: NSWorkspace.shared.notificationCenter, event: .screenLocked)
        observe(NSWorkspace.sessionDidBecomeActiveNotification, center: NSWorkspace.shared.notificationCenter, event: .screenUnlocked)
        observe(NSWorkspace.didWakeNotification, center: NSWorkspace.shared.notificationCenter, event: .wake)
        observe(NSNotification.Name.NSSystemClockDidChange, event: .clockOrTimezoneChanged)
        observe(NSNotification.Name.NSSystemTimeZoneDidChange, event: .clockOrTimezoneChanged)
        observe(NSNotification.Name.EKEventStoreChanged, event: .calendarStoreChanged)
        let startedGeneration = generation
        network.start { [weak self] status in
            Task { @MainActor in
                await self?.networkPathDidUpdate(status: status, expectedGeneration: startedGeneration)
            }
        }
    }

    public func stop() async {
        stopped = true
        generation &+= 1
        trailingNetworkTask?.cancel()
        trailingNetworkTask = nil
        removeObservers()
        network.stop()
    }

    private func observe(
        _ name: NSNotification.Name,
        center: NotificationCenter = .default,
        event: LifecycleEvent
    ) {
        let observedGeneration = generation
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard self?.generation == observedGeneration, self?.stopped == false else { return }
                switch event {
                case .screenLocked: await self?.screenDidLock()
                case .screenUnlocked: await self?.screenDidUnlock()
                case .wake: await self?.didWake()
                case .clockOrTimezoneChanged: await self?.clockOrTimezoneDidChange()
                case .calendarDayChanged: await self?.calendarDayDidChange()
                case .calendarStoreChanged: await self?.calendarStoreDidChange()
                case .networkBecameUsable: break
                }
            }
        }
        observationTokens.append((center, token))
    }

    private func removeObservers() {
        for observation in observationTokens { observation.center.removeObserver(observation.token) }
        observationTokens.removeAll()
    }

    public func screenDidLock() async {
        guard !stopped else { return }
        screenLock.setLocked(true)
        await handler.handle(.screenLocked)
    }

    public func screenDidUnlock() async {
        guard !stopped else { return }
        screenLock.setLocked(false)
        await handler.handle(.screenUnlocked)
    }

    public func didWake() async {
        guard !stopped else { return }
        await handler.handle(.wake)
    }

    public func calendarDayDidChange() async {
        guard !stopped else { return }
        await handler.handle(.calendarDayChanged)
    }

    public func clockOrTimezoneDidChange() async {
        guard !stopped else { return }
        await handler.handle(.clockOrTimezoneChanged)
    }

    public func calendarStoreDidChange() async {
        guard !stopped else { return }
        await handler.handle(.calendarStoreChanged)
    }

    public func checkCalendarDay(now: Date, calendar: Calendar = .current) async {
        let day = calendar.startOfDay(for: now)
        if let lastCalendarDay, lastCalendarDay != day {
            await calendarDayDidChange()
        }
        lastCalendarDay = day
    }

    private func networkPathDidUpdate(status: NWPath.Status, expectedGeneration: UInt64) async {
        guard generation == expectedGeneration, !stopped else { return }
        await networkPathDidUpdate(status: status)
    }

    /// The first satisfied path is only an observation. A real unusable→usable transition is
    /// immediate; later transitions inside the coalescing window produce one trailing event.
    public func networkPathDidUpdate(status: NWPath.Status) async {
        guard !stopped else { return }
        let previous = lastNetworkStatus
        lastNetworkStatus = status
        guard status == .satisfied, previous == .unsatisfied else { return }
        let now = clock.now
        if let lastNetworkRefresh {
            let elapsed = now.timeIntervalSince(lastNetworkRefresh)
            if elapsed >= coalescingInterval {
                trailingNetworkTask?.cancel()
                trailingNetworkTask = nil
                self.lastNetworkRefresh = now
                await handler.handle(.networkBecameUsable)
                return
            }
            guard trailingNetworkTask == nil else { return }
            let remaining = max(0, coalescingInterval - elapsed)
            let currentGeneration = generation
            trailingNetworkTask = Task { @MainActor in
                do {
                    try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                } catch {
                    return
                }
                guard self.generation == currentGeneration, !self.stopped else { return }
                self.lastNetworkRefresh = self.clock.now
                self.trailingNetworkTask = nil
                await self.handler.handle(.networkBecameUsable)
            }
            return
        }
        lastNetworkRefresh = now
        await handler.handle(.networkBecameUsable)
    }
}
