import Foundation
import HorizonLensCore
@testable import HorizonLensServices
import XCTest

@MainActor
final class ScriptServiceTests: XCTestCase {
    func testPayloadHasExactFourteenValuesInHandlerOrder() {
        let event = ServiceFixtures.event(
            id: "occurrence-id",
            link: ServiceFixtures.link(),
            attendees: [
                EventAttendee(name: "Alice", email: "alice@example.com"),
                EventAttendee(name: "Bob", email: nil)
            ]
        )
        let payload = AppleScriptPayload(event: event)
        XCTAssertEqual(payload.count, 14)
        XCTAssertEqual(payload.values[0], .string("raw-occurrence-id"))
        XCTAssertEqual(payload.values[1], .string("Planning"))
        XCTAssertEqual(payload.values[2], .bool(false))
        XCTAssertEqual(payload.values[3], .date(event.startDate))
        XCTAssertEqual(payload.values[4], .date(event.endDate))
        XCTAssertEqual(payload.values[5], .string("EMPTY"))
        XCTAssertEqual(payload.values[6], .bool(false))
        XCTAssertEqual(payload.values[7], .int32(2))
        XCTAssertEqual(payload.values[8], .string("https://zoom.us/j/123456"))
        XCTAssertEqual(payload.values[9], .string("Zoom"))
        XCTAssertEqual(payload.values[10], .string("EMPTY"))
        XCTAssertEqual(payload.values[11], .string("Work"))
        XCTAssertEqual(payload.values[12], .string("Test Source"))
        XCTAssertEqual(payload.values[13], .string("Alice <alice@example.com>, Bob <unknown>"))
    }

    func testScriptFileSaverBoundaryAtomicWriteAndCommit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let saver = ScriptFileSaver(applicationScriptsDirectory: root)
        let store = InMemorySettingsStore()
        do {
            _ = try await saver.save(source: "bad", named: "eventStartScript.scpt", in: outside)
            XCTFail("Expected directory guard")
        } catch ScriptFileSaver.SaveError.invalidDirectory {
        } catch {
            throw error
        }
        XCTAssertEqual(store.value(for: .eventStartScript), "meetingStart")

        let url = try await saver.saveEventStartScript(source: "on meetingStart\nend", store: store)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "on meetingStart\nend")
        XCTAssertEqual(store.value(for: .eventStartScript), "on meetingStart\nend")
        XCTAssertEqual(store.value(for: .eventStartScriptLocation), root)
    }

    func testRunnerUsesPayloadAndForcedAlertOnFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = FakeAppleScriptTaskExecutor()
        let messages = FakeMessageCenter()
        let runner = AppleScriptRunner(
            taskExecutor: executor,
            messageCenter: messages,
            applicationScriptsDirectory: root,
            joinScriptLocation: root,
            joinScriptEnabled: true
        )
        let event = ServiceFixtures.event(link: ServiceFixtures.link())
        do {
            try await runner.run(eventStart: event)
            XCTFail("Expected missing-file error")
        } catch ScriptRunnerError.reported {
        } catch {
            throw error
        }
        XCTAssertTrue(messages.messages.contains { message in
            if case .scriptFailure = message { return true }
            return false
        })

        let scriptURL = root.appendingPathComponent("eventStartScript.scpt")
        try Data("on meetingStart\nend".utf8).write(to: scriptURL)
        try await runner.run(eventStart: event)
        XCTAssertEqual(executor.calls.count, 1)
        XCTAssertEqual(executor.calls[0].subroutine, "meetingStart")
        XCTAssertEqual(executor.calls[0].parameters.count, 14)

        let joinURL = root.appendingPathComponent("joinEventScript.scpt")
        try Data("on meetingStart\nend".utf8).write(to: joinURL)
        try await runner.runJoinScript(ifConfigured: event)
        XCTAssertEqual(executor.calls.count, 2)
        XCTAssertEqual(executor.calls[1].url, joinURL)
    }
}
