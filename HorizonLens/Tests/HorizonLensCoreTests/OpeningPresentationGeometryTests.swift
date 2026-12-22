import XCTest
@testable import HorizonLensCore

private func firstOpenURL(_ steps: [MeetingOpeningStep]) -> URL? {
    steps.compactMap { step in
        if case let .open(url, _) = step { return url }
        return nil
    }.first
}

final class OpeningPresentationGeometryTests: XCTestCase {
    func testZoomAppWebAppAndNativeFallbackTransforms() {
        let zoom = MeetingLink(service: .zoom, url: URL(string: "https://zoom.us/j/123456?pwd=abc")!)
        let appSettings = MeetingOpeningSettings(providerOpeningModes: [MeetingServiceID.zoom.rawValue: .zoomApp])
        let appSteps = MeetingOpeningPolicy.plan(link: zoom, settings: appSettings).steps
        XCTAssertEqual(firstOpenURL(appSteps)?.absoluteString, "zoommtg://zoom.us/join?confno=123456&pwd=abc")
        XCTAssertTrue(appSteps.contains { step in
            if case let .fallback(url, destination) = step {
                return url == zoom.url && destination == .systemDefault
            }
            return false
        })

        let personal = MeetingLink(service: .zoom, url: URL(string: "https://zoom.us/my/room")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: personal, settings: appSettings).steps)?.absoluteString, personal.url.absoluteString)

        let webSettings = MeetingOpeningSettings(providerOpeningModes: [MeetingServiceID.zoom.rawValue: .zoomWebApp])
        let web = MeetingLink(service: .zoom, url: URL(string: "https://zoom.us/j/123456?pwd=abc#frag")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: web, settings: webSettings).steps)?.absoluteString, "https://app.zoom.us/wc/123456/start?pwd=abc")
        let invalid = MeetingLink(service: .zoom, url: URL(string: "https://zoom.us/j/123")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: invalid, settings: webSettings).steps), invalid.url)
        let gov = MeetingLink(service: .zoom, url: URL(string: "https://zoomgov.com/j/123456")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: gov, settings: webSettings).steps)?.absoluteString, "https://app.zoom.us/wc/123456/start")

        let native = MeetingLink(service: .zoom, url: URL(string: "zoommtg://zoom.us/join?confno=123456&pwd=abc")!)
        let nativeSteps = MeetingOpeningPolicy.plan(link: native).steps
        XCTAssertEqual(firstOpenURL(nativeSteps), native.url)
        XCTAssertTrue(nativeSteps.contains { step in
            if case let .fallback(url, _) = step {
                return url.absoluteString == "https://zoom.us/j/123456?pwd=abc"
            }
            return false
        })
    }

    func testTeamsJitsiAndSlackTransforms() {
        let teamsSettings = MeetingOpeningSettings(providerOpeningModes: [MeetingServiceID.microsoftTeams.rawValue: .teamsApp])
        let teams = MeetingLink(service: .microsoftTeams, url: URL(string: "https://teams.microsoft.com/l/meetup-join/abc")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: teams, settings: teamsSettings).steps)?.scheme, "msteams")

        let jitsiSettings = MeetingOpeningSettings(providerOpeningModes: [MeetingServiceID.jitsi.rawValue: .jitsiApp])
        let jitsi = MeetingLink(service: .jitsi, url: URL(string: "https://meet.jit.si/room")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: jitsi, settings: jitsiSettings).steps)?.scheme, "jitsi-meet")

        let slackSettings = MeetingOpeningSettings(providerOpeningModes: [MeetingServiceID.slack.rawValue: .slackApp])
        let slack = MeetingLink(service: .slack, url: URL(string: "https://app.slack.com/huddle/T123/C456")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: slack, settings: slackSettings).steps)?.absoluteString, "slack://join-huddle?team=T123&id=C456")
    }

    func testMeetFaceTimePhoneAndJoinScriptOrdering() {
        let meetSettings = MeetingOpeningSettings(providerOpeningModes: [MeetingServiceID.googleMeet.rawValue: .meetInOne])
        let meet = MeetingLink(service: .googleMeet, url: URL(string: "https://meet.google.com/abc-defg-hij")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: meet, settings: meetSettings).steps)?.absoluteString, "meetinone://url=https://meet.google.com/abc-defg-hij")

        let pwaSettings = MeetingOpeningSettings(providerOpeningModes: [MeetingServiceID.googleMeet.rawValue: .googleMeetPWA], chromePWAInstalled: true)
        let pwaSteps = MeetingOpeningPolicy.plan(link: meet, settings: pwaSettings).steps
        let invalidPWA = MeetingLink(service: .googleMeet, url: URL(string: "https://meet.google.com/not/a/meeting")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: invalidPWA, settings: pwaSettings).steps), invalidPWA.url)
        XCTAssertTrue(pwaSteps.contains { step in
            if case let .open(_, destination) = step {
                if case let .application(bundleID, activation, recentItems) = destination {
                    return bundleID == "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan" && activation && !recentItems
                }
            }
            return false
        })

        let face = MeetingLink(service: .facetime, url: URL(string: "facetime.apple.com/join/123")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: face).steps)?.absoluteString, "facetime://facetime.apple.com/join/123")
        let phone = MeetingLink(service: .phone, url: URL(string: "+15551234567")!)
        XCTAssertEqual(firstOpenURL(MeetingOpeningPolicy.plan(link: phone).steps)?.absoluteString, "tel://+15551234567")

        let event = MeetingOpeningEvent(id: "event", primaryLink: meet)
        let joined = MeetingOpeningPolicy.action(for: event, runJoinScript: true)
        XCTAssertEqual(joined.first, .runJoinScript(eventID: "event"))
        let direct = MeetingOpeningPolicy.action(for: MeetingOpeningEvent(id: "event", eventURL: meet.url), runJoinScript: true)
        XCTAssertFalse(direct.contains { if case .runJoinScript = $0 { return true }; return false })
        XCTAssertEqual(firstOpenURL(direct), meet.url)
    }

    func testCreationDestinationsAndCustomValidation() {
        XCTAssertEqual(MeetingOpeningPolicy.creationURL(service: .zoom)?.absoluteString, "https://zoom.us/start?confno=123456789&zc=0")
        XCTAssertEqual(MeetingOpeningPolicy.creationURL(service: .googleMeet)?.absoluteString, "https://meet.google.com/new")
        XCTAssertEqual(MeetingOpeningPolicy.creationURL(service: .microsoftTeams)?.absoluteString, "https://teams.microsoft.com/l/meeting/new?subject=")
        XCTAssertNil(MeetingOpeningPolicy.creationURL(service: .customURL, customURL: "not a URL"))
        XCTAssertEqual(MeetingOpeningPolicy.creationURL(service: .customURL, customURL: "https://example.com/new")?.host, "example.com")
        let browser = Browser(name: "Create Browser", path: "/Applications/CreateBrowser.app")
        let creation = MeetingOpeningPolicy.creationPlan(
            service: .zoom,
            settings: MeetingOpeningSettings(createMeetingBrowser: browser)
        )
        XCTAssertEqual(creation?.service, .zoom)
        XCTAssertTrue(creation?.steps.contains { step in
            if case let .open(_, destination) = step {
                return destination == .browser(browser)
            }
            return false
        } == true)
    }

    func testExactTitleBudgetNewlineOrderingAndPresentationModes() {
        XCTAssertEqual(StatusBarTitlePolicy.shorten("12345\n67890", limit: 8), "12345\n6...")
        XCTAssertEqual(StatusBarTitlePolicy.title("12345\n67890", format: .show, limit: 8), "12345 6...")
        XCTAssertEqual(StatusBarTitlePolicy.shorten("abc", limit: 0), "...")
        XCTAssertEqual(StatusBarTitlePolicy.shorten("abc", limit: 1), "...")
        XCTAssertEqual(StatusBarTitlePolicy.title(nil, format: .show, limit: 55), "No title")
        XCTAssertEqual(StatusBarTitlePolicy.title("", format: .show, limit: 55), "")
        XCTAssertEqual(StatusBarTitlePolicy.title("", format: .show, limit: 0), "")

        let now = Fixtures.now
        let event = Fixtures.event(start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200))
        let thresholdSettings = StatusBarPresenterSettings(farEventEnabled: true, farEventThresholdMinutes: 60)
        XCTAssertEqual(StatusBarPresentationPolicy.presentation(nextEvent: event, settings: thresholdSettings, now: now, calendar: Fixtures.calendar()).mode, .afterThreshold)
        let near = Fixtures.event(start: now.addingTimeInterval(3599), end: now.addingTimeInterval(7200))
        XCTAssertEqual(StatusBarPresentationPolicy.presentation(nextEvent: near, settings: thresholdSettings, now: now, calendar: Fixtures.calendar()).mode, .nextEvent)
        XCTAssertEqual(StatusBarPresentationPolicy.presentation(nextEvent: nil, settings: StatusBarPresenterSettings(hasSelectedCalendars: false), now: now, calendar: Fixtures.calendar()).mode, .idle)
        XCTAssertEqual(StatusBarPresentationPolicy.presentation(nextEvent: nil, settings: StatusBarPresenterSettings(), now: now, calendar: Fixtures.calendar()).mode, .noUpcoming)
    }

    func testIconLayoutParticipationAndCountdownPolicies() {
        let now = Fixtures.now
        let event = Fixtures.event(
            start: now.addingTimeInterval(-100),
            end: now.addingTimeInterval(3600),
            link: Fixtures.link("https://zoom.us/j/123456"),
            participationStatus: .pending
        )
        let settings = StatusBarPresenterSettings(
            timeFormat: .show_under_title,
            iconFormat: .eventtype,
            pendingAppearance: .show_inactive
        )
        let stacked = StatusBarPresentationPolicy.presentation(nextEvent: event, settings: settings, now: now, calendar: Fixtures.calendar())
        XCTAssertEqual(stacked.icon, StatusBarIcon.service("zoom_icon"))
        XCTAssertEqual(stacked.timeLayout, StatusBarTimeLayout.stacked)
        XCTAssertEqual(stacked.participationStyle, StatusBarParticipationStyle.inactive)
        XCTAssertTrue(stacked.time.contains("left"))

        let inline = StatusBarPresentationPolicy.presentation(nextEvent: event, settings: StatusBarPresenterSettings(pendingAppearance: .show_inactive), now: now, calendar: Fixtures.calendar())
        XCTAssertEqual(inline.participationStyle, StatusBarParticipationStyle.normal)
        let future = Fixtures.event(start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200))
        XCTAssertTrue(StatusBarPresentationPolicy.countdown(for: future, now: now, calendar: Fixtures.calendar(), locale: Locale(identifier: "en_US_POSIX")).hasPrefix("in "))
        XCTAssertTrue(StatusBarPresentationPolicy.menuCountdown(for: future, now: now, calendar: Fixtures.calendar(), locale: Locale(identifier: "en_US_POSIX"))?.hasPrefix("in ") == true)
        XCTAssertEqual(stacked.metrics.inlineFontSize, 13)
        XCTAssertEqual(stacked.metrics.stackedIconSize, 16)
        XCTAssertEqual(stacked.metrics.stackedTitleFontSize, 10)
        XCTAssertEqual(stacked.metrics.stackedTimeFontSize, 9)
        XCTAssertNil(StatusBarPresentationPolicy.menuCountdown(for: event, now: now, calendar: Fixtures.calendar()))
        XCTAssertNil(StatusBarPresentationPolicy.menuCountdown(for: Fixtures.event(isAllDay: true), now: now, calendar: Fixtures.calendar()))
    }

    func testCutoutResolutionAndOptionThreeGeometry() {
        let screen = Fixtures.rect(0, 0, 1512, 982)
        let visible = Fixtures.rect(0, 0, 1512, 954)
        let notch = IslandGeometryResolver.resolve(
            screenRect: screen,
            visibleFrame: visible,
            safeAreaTop: 59,
            auxiliaryTopLeftArea: Fixtures.rect(0, 923, 660, 59),
            auxiliaryTopRightArea: Fixtures.rect(852, 923, 660, 59)
        )
        guard case let .bezelNotch(cutout, height) = notch else {
            return XCTFail("Expected bezel notch")
        }
        XCTAssertEqual(height, 28)
        XCTAssertEqual(cutout.size.width, 192)

        let pill = IslandGeometryResolver.resolve(
            screenRect: screen,
            visibleFrame: visible,
            safeAreaTop: 24,
            auxiliaryTopLeftArea: Fixtures.rect(0, 958, 716, 24),
            auxiliaryTopRightArea: Fixtures.rect(796, 958, 716, 24)
        )
        guard case .topPillCutout = pill else {
            return XCTFail("Expected pill cutout")
        }
        let notchless = IslandGeometryResolver.resolve(screenRect: screen, visibleFrame: visible, safeAreaTop: 0)
        guard case .notchlessDisplay = notchless else {
            return XCTFail("Expected notchless display")
        }

        let collapsed = IslandGeometryResolver.mountingFrame(for: notchless, state: .collapsed, screenRect: screen)
        XCTAssertEqual(collapsed.size.width, 316)
        XCTAssertEqual(collapsed.size.height, 36)
        XCTAssertEqual(collapsed.outerRadius, 18)
        XCTAssertEqual(collapsed.innerRadius, 12)
        let expanded = IslandGeometryResolver.mountingFrame(for: notchless, state: .expanded, screenRect: screen)
        XCTAssertEqual(expanded.size.width, 576)
        XCTAssertEqual(expanded.size.height, 176)
        XCTAssertEqual(expanded.outerRadius, 28)
        XCTAssertEqual(expanded.innerRadius, 14)
        let alert = IslandGeometryResolver.mountingFrame(for: notchless, state: .alert, screenRect: screen)
        XCTAssertEqual(alert.size.width, 436)
        XCTAssertEqual(alert.size.height, 108)
        XCTAssertEqual(alert.outerRadius, 26)
    }
}
