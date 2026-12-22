import Foundation
@preconcurrency import Network
import HorizonLensCore
@testable import HorizonLensServices
import XCTest

@MainActor
final class LifecycleDiagnosticsPatronageTests: XCTestCase {
    func testReachabilityCoalescingAndGenerationGuard() async throws {
        let now = ServiceFixtures.now
        let clock = ServiceTestClock(now: now)
        let handler = FakeLifecycleHandler()
        let network = FakeNetworkPathObserver()
        let observer = LifecycleObserver(
            handler: handler,
            clock: clock,
            reachabilityCoalescingInterval: 0.05,
            network: network
        )
        observer.start()
        await observer.networkPathDidUpdate(status: .satisfied)
        XCTAssertTrue(handler.events.isEmpty)
        await observer.networkPathDidUpdate(status: .unsatisfied)
        await observer.networkPathDidUpdate(status: .satisfied)
        XCTAssertEqual(handler.events, [.networkBecameUsable])

        await observer.networkPathDidUpdate(status: .unsatisfied)
        await observer.networkPathDidUpdate(status: .satisfied)
        XCTAssertEqual(handler.events.count, 1)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(handler.events, [.networkBecameUsable, .networkBecameUsable])

        await observer.stop()
        await observer.networkPathDidUpdate(status: .unsatisfied)
        await observer.networkPathDidUpdate(status: .satisfied)
        XCTAssertEqual(handler.events.count, 2)
        XCTAssertEqual(network.stopCount, 1)
    }

    func testStaleNetworkCallbackIsRejectedAfterRestart() async throws {
        let handler = FakeLifecycleHandler()
        let network = FakeNetworkPathObserver()
        let observer = LifecycleObserver(handler: handler, network: network)
        observer.start()
        let staleHandler = network.handler
        await observer.stop()
        observer.start()
        staleHandler?(.unsatisfied)
        staleHandler?(.satisfied)
        try await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertTrue(handler.events.isEmpty)
        await observer.stop()
    }

    func testLifecycleLockWakeDayAndClockEvents() async {
        let handler = FakeLifecycleHandler()
        let observer = LifecycleObserver(handler: handler, network: FakeNetworkPathObserver())
        await observer.screenDidLock()
        XCTAssertTrue(observer.screenIsLocked)
        await observer.screenDidUnlock()
        XCTAssertFalse(observer.screenIsLocked)
        await observer.didWake()
        await observer.clockOrTimezoneDidChange()
        let now = ServiceFixtures.now
        await observer.checkCalendarDay(now: now, calendar: .current)
        await observer.checkCalendarDay(now: now.addingTimeInterval(86_400), calendar: .current)
        XCTAssertEqual(handler.events, [
            .screenLocked,
            .screenUnlocked,
            .wake,
            .clockOrTimezoneChanged,
            .calendarDayChanged
        ])
    }

    func testDiagnosticsRedactsURLsCalendarIDsAndUsesISODates() {
        let now = ServiceFixtures.now
        let health = ProviderHealth(
            lastSuccessfulRefresh: now,
            lastAttemptedRefresh: now,
            lastErrorDescription: "failed https://secret.example/path",
            isStale: true
        )
        let input = DiagnosticsReportInput(
            health: health,
            calendarIDs: ["private-calendar-id"],
            additionalText: "ical://ekevent/private file:///private abc@group.calendar.google.com private-calendar-id"
        )
        let report = DiagnosticsReportBuilder.build(input: input)
        XCTAssertFalse(report.contains("secret.example"))
        XCTAssertFalse(report.contains("ekevent"))
        XCTAssertFalse(report.contains("file:///private"))
        XCTAssertFalse(report.contains("abc@group.calendar.google.com"))
        XCTAssertFalse(report.contains("private-calendar-id"))
        XCTAssertTrue(report.contains("Last successful refresh: 2023-11-14T22:13:20Z"))
        XCTAssertTrue(report.contains("Visible events: 0"))
    }

    func testPatronageQuantityDeduplicationAndRestore() async {
        let settings = InMemorySettingsStore()
        let store = FakePatronageStore()
        let first = PatronageTransaction(
            id: 1,
            productID: PatronageProduct.threeMonth.rawValue,
            quantity: 2
        )
        store.purchaseResult = .purchased(first)
        let service = PatronageService(store: store, settings: settings)
        let result = await service.purchase(PatronageProduct.threeMonth.rawValue)
        XCTAssertEqual(result, .purchased(first))
        XCTAssertEqual(settings.value(for: .patronageDuration), 6)
        XCTAssertEqual(settings.value(for: .processedPatronageTransactionIDs), ["1"])

        _ = await service.purchase(PatronageProduct.threeMonth.rawValue)
        XCTAssertEqual(settings.value(for: .patronageDuration), 6)
        store.entitlements = [
            first,
            PatronageTransaction(id: 2, productID: PatronageProduct.sixMonth.rawValue, quantity: 3)
        ]
        let restoreResult = await service.restore()
        XCTAssertEqual(restoreResult, .restored)
        XCTAssertEqual(store.syncCount, 1)
        XCTAssertEqual(settings.value(for: .patronageDuration), 24)
        XCTAssertEqual(settings.value(for: .processedPatronageTransactionIDs), ["1", "2"])
        XCTAssertTrue(store.finishedIDs.contains(2))
        XCTAssertEqual(PatronageProduct.allCases.map(\.rawValue), [
            "com.horizonlens.app.patronage.3Month",
            "com.horizonlens.app.patronage.6Month",
            "com.horizonlens.app.patronage.12Month"
        ])
    }
}
