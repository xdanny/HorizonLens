import Foundation
import HorizonLensCore
@testable import HorizonLensServices
import XCTest

@MainActor
final class OpeningServiceTests: XCTestCase {
    func testJoinScriptOrderingFailureAlertAndDirectActions() async {
        let log = ServiceLog()
        let workspace = FakeWorkspace(log: log)
        let script = FakeScriptRunner(log: log)
        script.joinError = NSError(domain: "Script", code: 1)
        let messages = FakeMessageCenter()
        let opener = SystemMeetingOpener(
            workspace: workspace,
            scriptRunner: script,
            messageCenter: messages,
            clipboard: FakeClipboard(),
            runJoinScript: true
        )
        let event = ServiceFixtures.event(link: ServiceFixtures.link("https://example.com/meeting", service: .other))
        await opener.open(event: event)
        XCTAssertEqual(log.entries, ["joinScript:event-1", "open:https://example.com/meeting"])
        XCTAssertTrue(messages.messages.contains { message in
            if case .scriptFailure = message { return true }
            return false
        })

        await opener.open(bookmark: Bookmark(name: "Bookmark", service: "Zoom", url: URL(string: "https://example.com/bookmark")!))
        await opener.open(alternate: MeetingLinkCandidate(
            url: URL(string: "https://example.com/alternate")!,
            service: .other,
            source: .customRegex
        ))
        await opener.open(eventURL: URL(string: "https://example.com/event")!)
        await opener.openFromClipboard(string: "https://example.com/clipboard")
        XCTAssertEqual(script.joinCalls, ["event-1"])
    }

    func testClipboardCustomRegexPrecedesBuiltinsAndMessages() async {
        let workspace = FakeWorkspace()
        let messages = FakeMessageCenter()
        let opener = SystemMeetingOpener(
            workspace: workspace,
            messageCenter: messages,
            clipboard: FakeClipboard(),
            customRegexes: [#"https://custom\.example/[A-Za-z0-9]+"#]
        )
        await opener.openFromClipboard(string: "https://zoom.us/j/123456 https://custom.example/abc")
        XCTAssertEqual(workspace.calls.first?.url.absoluteString, "https://custom.example/abc")
        XCTAssertEqual(workspace.calls.first?.destination, .systemDefault)

        await opener.openFromClipboard(string: "   ")
        await opener.openFromClipboard(string: "not a url")
        XCTAssertTrue(messages.messages.contains(.meeting(.emptyClipboard)))
        XCTAssertTrue(messages.messages.contains(.meeting(.invalidClipboard)))
    }

    func testBrowserManagerValidationSortingAndNilSafeDiscovery() async throws {
        let store = InMemorySettingsStore()
        let workspace = FakeWorkspace()
        workspace.handlers = [
            Browser(name: "Zed", path: "/Applications/Zed.app"),
            Browser(name: "Alpha", path: "/Applications/Alpha.app")
        ]
        let manager = BrowserManager(store: store, workspace: workspace)
        manager.discoverInstalled()
        XCTAssertEqual(store.value(for: .browsers).map(\.name), ["Alpha", "Zed"])
        XCTAssertThrowsError(try manager.add(Browser(name: "", path: "/tmp/Test")))
        try manager.add(Browser(name: "Alpha", path: "/Applications/Alpha2.app"))
        XCTAssertEqual(store.value(for: .browsers).filter { $0.name == "Alpha" }.count, 1)
        XCTAssertEqual(store.value(for: .browsers).filter { $0.name == "Alpha" }.first?.path, "/Applications/Alpha2.app")
        XCTAssertEqual(manager.pickerOptions(current: .systemDefault).first, .systemDefault)

        // The LaunchServices discovery boundary must tolerate a nil result without trapping.
        _ = NSWorkspaceAdapter().discoverHTTPSHandlers()
    }

    func testCreationEmailAndFantasticalActions() async {
        let workspace = FakeWorkspace()
        workspace.installedBundleIDs.insert("com.flexibits.fantastical2.mac")
        let messages = FakeMessageCenter()
        let opener = SystemMeetingOpener(workspace: workspace, messageCenter: messages, clipboard: FakeClipboard())
        await opener.createMeeting(service: .customURL, customURL: "not a url")
        XCTAssertTrue(messages.messages.contains(.meeting(.invalidCreationURL)))

        let event = ServiceFixtures.event(
            title: "A title",
            attendees: [
                EventAttendee(name: "A", email: "a@example.com"),
                EventAttendee(name: "B", email: nil)
            ]
        )
        await opener.emailAttendees(for: event)
        XCTAssertEqual(workspace.emailCalls.first?.recipients, ["a@example.com"])
        XCTAssertEqual(workspace.emailCalls.first?.subject, "A title")

        await opener.openFantastical(for: event)
        let fantastical = workspace.calls.last?.url
        XCTAssertEqual(fantastical?.scheme, "x-fantastical3")
        XCTAssertEqual(fantastical?.host, "show")
        XCTAssertTrue(fantastical?.query?.contains("title=A+title") == true || fantastical?.query?.contains("title=A%20title") == true)
    }
}
