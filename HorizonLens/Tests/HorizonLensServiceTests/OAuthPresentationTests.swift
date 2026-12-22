import AuthenticationServices
import AppKit
import Foundation
import HorizonLensProviders
import XCTest

@MainActor
final class OAuthPresentationTests: XCTestCase {
    func testPresentationContextUsesInjectedWindowAnchor() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let context = GoogleOAuthPresentationContext(windowProvider: { window })
        let session = ASWebAuthenticationSession(
            url: URL(string: "https://example.com/authorize")!,
            callbackURLScheme: "horizon-test"
        ) { _, _ in }
        XCTAssertTrue(context.presentationAnchor(for: session) === window)
    }
}
