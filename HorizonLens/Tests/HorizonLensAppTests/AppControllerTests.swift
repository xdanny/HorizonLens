import XCTest
import HorizonLensCore
@testable import HorizonLensApp

@MainActor
final class AppControllerTests: XCTestCase {
    func testDemoContainsLiveAndUpcomingMeetings() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let events = AppController.demoEvents(now: now)
        XCTAssertEqual(events.count, 4)
        XCTAssertTrue(events.contains { $0.title == "Q4 Platform Architecture Review" && $0.startDate < now && $0.endDate > now })
        XCTAssertTrue(events.contains { $0.title == "1:1 with Maya" && $0.startDate > now })
        XCTAssertTrue(events.contains { $0.title == "Design QA Sync" })
        XCTAssertTrue(events.contains { $0.title == "Release Readiness Huddle" })
        XCTAssertTrue(events.allSatisfy { $0.meetingLink != nil })
    }
}
