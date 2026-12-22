import XCTest
@testable import HorizonLensCore

final class MeetingDetectionTests: XCTestCase {
    func testSourcePriorityBeatsServiceTier() {
        let candidates = MeetingLinkDetector.allCandidates(
            conferenceURL: URL(string: "https://zoom.us/j/123456"),
            location: "https://youtube.com/watch?v=1",
            eventURL: URL(string: "https://meet.google.com/abc-defg-hij"),
            notes: "https://vimeo.com/event/123"
        )
        XCTAssertEqual(candidates.first?.source, .providerConferenceData)
        XCTAssertEqual(candidates.first?.service, .zoom)
    }

    func testWithinSourceTierPositionLengthAndLexicographicRanking() {
        let tier = MeetingLinkDetector.allCandidates(
            location: "https://custom.example.com/room https://zoom.us/j/123456",
            customRegexes: [#"https://custom\.example\.com/[a-z]+"#]
        )
        XCTAssertEqual(tier.first?.service, .zoom)

        let longer = MeetingLinkDetector.allCandidates(
            location: "https://zoom.us/j/123456 https://zoom.us/j/123456?pwd=abcdef"
        )
        XCTAssertEqual(longer.first?.url.absoluteString, "https://zoom.us/j/123456?pwd=abcdef")

        let lexical = MeetingLinkDetector.allCandidates(
            location: "https://zoom.us/j/654321 https://zoom.us/j/123456"
        )
        XCTAssertEqual(lexical.first?.url.absoluteString, "https://zoom.us/j/123456")
    }

    func testSchemeLessKnownHostIsNotBuiltInDetected() {
        XCTAssertTrue(MeetingLinkDetector.allCandidates(location: "zoom.us/j/123456").isEmpty)
    }

    func testSafeLinksGoogleClariAndMixedNestedRedirects() {
        let target = "https://zoom.us/j/123456?pwd=abc"
        let encoded = Fixtures.percentEncode(target)
        let safe = "https://nam01.safelinks.protection.outlook.com/?url=\(encoded)&data=tracking&amp;foo=bar"
        XCTAssertEqual(RedirectUnwrapper.unwrap(safe), target)

        let google = "https://www.google.co.uk/url?q=\(encoded)&sa=U"
        XCTAssertEqual(RedirectUnwrapper.unwrap(google), target)
        XCTAssertEqual(RedirectUnwrapper.unwrap("http://www.google.com/url?q=\(encoded)"), "http://www.google.com/url?q=\(encoded)")

        let clari = "http://go.copilot.clari.com/hangout/abc-defg-hij/"
        XCTAssertEqual(RedirectUnwrapper.unwrap(clari), "https://meet.google.com/abc-defg-hij")
        XCTAssertEqual(RedirectUnwrapper.unwrap("https://go.copilot.clari.com/hangout/abc-defg-hij-extra"), "https://go.copilot.clari.com/hangout/abc-defg-hij-extra")
        XCTAssertEqual(RedirectUnwrapper.unwrap("https://go.copilot.clari.com/hangout/abc-defg-hij.extra"), "https://go.copilot.clari.com/hangout/abc-defg-hij.extra")
        let lookalike = "https://google.evil.com/url?q=\(encoded)"
        XCTAssertEqual(RedirectUnwrapper.unwrap(lookalike), lookalike)

        let nestedGoogle = "https://www.google.com/url?q=\(Fixtures.percentEncode(target))&sa=U"
        let nestedSafe = "https://nam01.safelinks.protection.outlook.com/?url=\(Fixtures.percentEncode(nestedGoogle))&data=x"
        XCTAssertEqual(RedirectUnwrapper.unwrap(nestedSafe), target)
    }

    func testMalformedRedirectAndNestedPassCap() {
        let malformed = "https://www.google.com/url?q=https%3A%2F%2Fzoom.us%2Fj%2F123456%ZZ"
        XCTAssertEqual(RedirectUnwrapper.unwrap(malformed), malformed)

        let target = "https://zoom.us/j/123456"
        var nested = target
        for _ in 0..<33 {
            nested = "https://www.google.com/url?q=\(Fixtures.percentEncode(nested))&sa=U"
        }
        let result = RedirectUnwrapper.unwrap(nested)
        XCTAssertNotEqual(result, target)
        XCTAssertTrue(result.contains("google.com/url"))
    }

    func testHTMLPlainTextNormalizationAndEntityBoundaries() {
        let input = "<div>Hello&nbsp;<b>world</b></div><script>bad()</script><style>x</style><p>&#x1F600; &copy; &unknown; &amp; &#0;</p>"
        let result = HTMLPlainText.normalize(input)
        XCTAssertFalse(result.contains("bad()"))
        XCTAssertFalse(result.contains("<script"))
        XCTAssertTrue(result.contains("Hello world"))
        XCTAssertTrue(result.contains("😀"))
        XCTAssertTrue(result.contains("©"))
        XCTAssertTrue(result.contains("&unknown;"))
        XCTAssertTrue(result.contains("&#0;"))
        XCTAssertEqual(HTMLPlainText.normalize("Fish &amp; Chips"), "Fish &amp; Chips")
    }

    func testCustomRegexOrderAndStandaloneDifference() {
        let text = "https://zoom.us/j/123456 https://example.com/abc"
        let patterns = ["[", "https://example\\.com/[a-z]+", "https://zoom\\.us/j/[0-9]+"]
        let event = MeetingLinkDetector.allCandidates(location: text, customRegexes: patterns)
        XCTAssertEqual(event.first?.source, .location)
        XCTAssertEqual(event.first?.service, .zoom)

        let standalone = MeetingLinkDetector.standaloneCandidates(text, customRegexes: patterns)
        XCTAssertEqual(standalone.first?.source, .customRegex)
        XCTAssertEqual(standalone.first?.service, .other)
        XCTAssertEqual(standalone.first?.url.absoluteString, "https://example.com/abc")
    }

    func testGoogleMeetCanonicalizationPreservesQueryFragmentAndAliasRules() {
        let url = URL(string: "https://meet.google.com/abc-defg-hij?authuser=old&foo=bar#frag")!
        let canonical = MeetingLinkDetector.canonicalizeGoogleMeet(
            url,
            currentUserEmail: "Foo.Bar+tag@Gmail.com",
            calendarEmail: "calendar@example.com"
        )
        let items = URLComponents(url: canonical, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items?.first(where: { $0.name == "authuser" })?.value, "Foo.Bar@Gmail.com")
        XCTAssertEqual(items?.first(where: { $0.name == "foo" })?.value, "bar")
        XCTAssertEqual(canonical.fragment, "frag")

        let nonGmail = MeetingLinkDetector.canonicalizeGoogleMeet(
            url,
            currentUserEmail: "user+tag@example.com"
        )
        XCTAssertEqual(URLComponents(url: nonGmail, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "authuser" })?.value, "user+tag@example.com")
    }

    func testDetectionCanonicalizesAndDeduplicatesMeetURLs() {
        let first = "https://meet.google.com/abc-defg-hij?authuser=old&foo=bar#frag"
        let second = "https://meet.google.com/abc-defg-hij?authuser=other&foo=bar#frag"
        let candidates = MeetingLinkDetector.allCandidates(
            notes: "\(first) \(second)",
            currentUserEmail: "user@gmail.com"
        )
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates.first?.url.absoluteString, "https://meet.google.com/abc-defg-hij?foo=bar&authuser=user@gmail.com#frag")
    }

    func testCandidateEqualityExcludesMatchLocation() {
        let url = URL(string: "https://zoom.us/j/123456")!
        let first = MeetingLinkCandidate(url: url, service: .zoom, source: .location, matchLocation: 0)
        let second = MeetingLinkCandidate(url: url, service: .zoom, source: .location, matchLocation: 20)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.hashValue, second.hashValue)
    }
}
