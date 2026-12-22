import Foundation
import XCTest
@testable import HorizonLensCore
@testable import HorizonLensProviders

final class TestClock: Clock, @unchecked Sendable {
    var now: Date
    init(now: Date) { self.now = now }
}

actor ImmediateOAuthBrowser: GoogleOAuthBrowser {
    private let redirectURI: String
    private(set) var authorizationURLs: [URL] = []

    init(redirectURI: String) { self.redirectURI = redirectURI }

    func authenticate(url: URL, callbackScheme: String) throws -> URL {
        authorizationURLs.append(url)
        guard let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "state" })?.value else {
            throw GoogleOAuthError.invalidConfiguration("Missing state")
        }
        return URL(string: "\(redirectURI)?code=code-\(authorizationURLs.count)&state=\(state)")!
    }

    func cancel() async {}
}

/// Holds token endpoint calls until a test explicitly releases them.
actor BlockingOAuthTransport: GoogleTransport {
    private var responses: [FakeGoogleResponse]
    private var held: [CheckedContinuation<FakeGoogleResponse, Error>] = []
    private var requestWaiters: [(String, CheckedContinuation<URLRequest, Never>)] = []
    private var tokenRequestCursor = 0
    private(set) var requests: [URLRequest] = []

    init(responses: [FakeGoogleResponse]) { self.responses = responses }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        for index in requestWaiters.indices where requestWaiters[index].0 == request.url?.path {
            tokenRequestCursor += 1
            requestWaiters[index].1.resume(returning: request)
            requestWaiters.remove(at: index)
            break
        }
        if request.url?.path.hasSuffix("/token") == true {
            let response = try await withCheckedThrowingContinuation { continuation in
                held.append(continuation)
            }
            return try Self.response(response, request: request)
        }
        guard !responses.isEmpty else { throw GoogleOAuthError.transport("No fake response") }
        return try Self.response(responses.removeFirst(), request: request)
    }

    func waitForTokenRequest() async -> URLRequest {
        let path = "/token"
        let matching = requests.filter { $0.url?.path.hasSuffix(path) == true }
        if tokenRequestCursor < matching.count {
            defer { tokenRequestCursor += 1 }
            return matching[tokenRequestCursor]
        }
        return await withCheckedContinuation { continuation in
            requestWaiters.append((path, continuation))
        }
    }

    func releaseNext(status: Int = 200, body: Data = Data()) {
        guard !held.isEmpty else { return }
        held.removeFirst().resume(returning: FakeGoogleResponse(status: status, body: body))
    }

    private static func response(_ fake: FakeGoogleResponse, request: URLRequest) throws -> (Data, URLResponse) {
        if let error = fake.error { throw error }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: fake.status, httpVersion: nil, headerFields: nil) else {
            throw GoogleOAuthError.transport("Invalid fake response")
        }
        return (fake.body, response)
    }
}

actor DelayedSaveOAuthTokenStorage: OAuthTokenStorage {
    private(set) var record: OAuthTokenRecord?
    private var saveReleases: [CheckedContinuation<Void, Never>] = []
    private var saveWaiters: [CheckedContinuation<Void, Never>] = []
    private var saveCursor = 0
    private var saveCount = 0

    init(record: OAuthTokenRecord?) { self.record = record }

    func load() -> OAuthTokenRecord? { record }

    func save(_ newRecord: OAuthTokenRecord) async {
        saveCount += 1
        for waiter in saveWaiters { waiter.resume(returning: ()) }
        saveWaiters.removeAll()
        await withCheckedContinuation { saveReleases.append($0) }
        record = newRecord
    }

    func delete() { record = nil }

    func waitForSave() async {
        if saveCursor < saveCount {
            saveCursor += 1
            return
        }
        await withCheckedContinuation { saveWaiters.append($0) }
    }

    func releaseSave() {
        guard !saveReleases.isEmpty else { return }
        saveReleases.removeFirst().resume(returning: ())
    }
}

actor CancelSignalingOAuthBrowser: GoogleOAuthBrowser {
    private var cancelWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancelCount = 0
    private var cancelCursor = 0

    func authenticate(url: URL, callbackScheme: String) throws -> URL {
        throw GoogleOAuthError.authorizationCancelled
    }

    func cancel() async {
        cancelCount += 1
        for waiter in cancelWaiters { waiter.resume(returning: ()) }
        cancelWaiters.removeAll()
    }

    func waitForCancel() async {
        if cancelCursor < cancelCount {
            cancelCursor += 1
            return
        }
        await withCheckedContinuation { cancelWaiters.append($0) }
    }
}

actor RevocationCheckingTransport: GoogleTransport {
    let storage: InMemoryOAuthTokenStorage
    private(set) var revocationRequests: [URLRequest] = []
    private(set) var observedClearedLocalState = false

    init(storage: InMemoryOAuthTokenStorage) { self.storage = storage }

    func data(for request: URLRequest) throws -> (Data, URLResponse) {
        if request.url?.host == "oauth2.googleapis.com" {
            revocationRequests.append(request)
            observedClearedLocalState = storage.storedRecord == nil
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            throw GoogleOAuthError.transport("Invalid response")
        }
        return (Data(), response)
    }
}

final class GoogleOAuthTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let redirectURI = "com.googleusercontent.apps.123:/oauthredirect"

    private func discovery() -> FakeGoogleResponse {
        FakeGoogleResponse(body: try! JSONSerialization.data(withJSONObject: [
            "issuer": "https://accounts.google.com",
            "authorization_endpoint": "https://accounts.google.com/o/oauth2/v2/auth",
            "token_endpoint": "https://oauth2.googleapis.com/token"
        ]))
    }

    private func token(access: String = "new", refresh: String? = "refresh-new", expires: Int = 3600) -> FakeGoogleResponse {
        var object: [String: Any] = ["access_token": access, "expires_in": expires]
        if let refresh { object["refresh_token"] = refresh }
        return FakeGoogleResponse(body: try! JSONSerialization.data(withJSONObject: object))
    }

    private func session(
        storage: any OAuthTokenStorage,
        transport: any GoogleTransport,
        browser: (any GoogleOAuthBrowser)? = nil,
        timeout: TimeInterval = 1
    ) -> NativeGoogleOAuthSession {
        NativeGoogleOAuthSession(
            clientID: "123.apps.googleusercontent.com",
            redirectURI: redirectURI,
            tokenStorage: storage,
            transport: transport,
            clock: TestClock(now: now),
            browser: browser ?? ImmediateOAuthBrowser(redirectURI: redirectURI),
            refreshWaitTimeout: timeout
        )
    }

    private func expiredRecord(expiry: TimeInterval = -1) -> OAuthTokenRecord {
        OAuthTokenRecord(
            accessToken: "old",
            refreshToken: "refresh-old",
            accessTokenExpirationDate: now.addingTimeInterval(expiry),
            accountEmail: "user@example.com"
        )
    }

    func testFreshnessIsStrictlyMoreThan300Seconds() async throws {
        let freshStorage = InMemoryOAuthTokenStorage(record: expiredRecord(expiry: 301))
        let freshTransport = FakeGoogleTransport(responses: [])
        let freshSession = session(storage: freshStorage, transport: freshTransport)
        let freshToken = try await freshSession.accessToken(forceRefresh: false)
        XCTAssertEqual(freshToken, "old")
        let freshRequests = await freshTransport.requests
        XCTAssertTrue(freshRequests.isEmpty)

        let boundaryStorage = InMemoryOAuthTokenStorage(record: expiredRecord(expiry: 300))
        let boundaryTransport = FakeGoogleTransport(responses: [discovery(), token()])
        let boundarySession = session(storage: boundaryStorage, transport: boundaryTransport)
        let boundaryToken = try await boundarySession.accessToken(forceRefresh: false)
        XCTAssertEqual(boundaryToken, "new")
        XCTAssertEqual(boundaryStorage.storedRecord?.accessToken, "new")
    }

    func testOrdinaryRefreshesCoalesceAndForcedRefreshIsDistinct() async throws {
        let storage = InMemoryOAuthTokenStorage(record: expiredRecord())
        let transport = BlockingOAuthTransport(responses: [discovery()])
        let oauth = session(storage: storage, transport: transport)
        let first = Task { try await oauth.accessToken(forceRefresh: false) }
        let second = Task { try await oauth.accessToken(forceRefresh: false) }
        _ = await transport.waitForTokenRequest()
        await transport.releaseNext(body: token(access: "shared").body)
        let firstToken = try await first.value
        let secondToken = try await second.value
        XCTAssertEqual(firstToken, "shared")
        XCTAssertEqual(secondToken, "shared")
        var tokenRequests = await transport.requests.filter { $0.url?.path.hasSuffix("/token") == true }
        XCTAssertEqual(tokenRequests.count, 1)

        // A forced refresh is distinct from the ordinary operation already in flight.
        let forcedStorage = InMemoryOAuthTokenStorage(record: expiredRecord())
        let forcedTransport = BlockingOAuthTransport(responses: [discovery()])
        let forcedOAuth = session(storage: forcedStorage, transport: forcedTransport)
        let ordinary = Task { try await forcedOAuth.accessToken(forceRefresh: false) }
        _ = await forcedTransport.waitForTokenRequest()
        let forced = Task { try await forcedOAuth.accessToken(forceRefresh: true) }
        _ = await forcedTransport.waitForTokenRequest()
        await forcedTransport.releaseNext(body: token(access: "ordinary-late").body)
        do { _ = try await ordinary.value } catch {}
        await forcedTransport.releaseNext(body: token(access: "forced-new").body)
        let forcedToken = try await forced.value
        XCTAssertEqual(forcedToken, "forced-new")
        tokenRequests = await forcedTransport.requests.filter { $0.url?.path.hasSuffix("/token") == true }
        XCTAssertEqual(tokenRequests.count, 2)
        XCTAssertEqual(forcedStorage.storedRecord?.accessToken, "forced-new")
    }

    func testTransientFailurePreservesGrantAndEndpointRejectionClearsIt() async throws {
        let transientStorage = InMemoryOAuthTokenStorage(record: expiredRecord())
        let transientTransport = FakeGoogleTransport(responses: [
            discovery(),
            FakeGoogleResponse(error: GoogleOAuthError.transport("offline"))
        ])
        let transientSession = session(storage: transientStorage, transport: transientTransport)
        do {
            _ = try await transientSession.accessToken(forceRefresh: false)
            XCTFail("Expected transient failure")
        } catch GoogleOAuthError.transport {}
        XCTAssertEqual(transientStorage.storedRecord?.refreshToken, "refresh-old")

        let rejectedStorage = InMemoryOAuthTokenStorage(record: expiredRecord())
        let rejectedTransport = FakeGoogleTransport(responses: [discovery(), FakeGoogleResponse.token(status: 400)])
        let rejectedSession = session(storage: rejectedStorage, transport: rejectedTransport)
        do {
            _ = try await rejectedSession.accessToken(forceRefresh: false)
            XCTFail("Expected token rejection")
        } catch GoogleOAuthError.tokenRejected {}
        XCTAssertNil(rejectedStorage.storedRecord)
    }

    func testSignOutClearsLocalStateBeforeConcurrentRevocation() async {
        let storage = InMemoryOAuthTokenStorage(record: expiredRecord())
        let transport = RevocationCheckingTransport(storage: storage)
        let oauth = session(storage: storage, transport: transport)
        await oauth.signOut()
        XCTAssertNil(storage.storedRecord)
        let requests = await transport.revocationRequests
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy { $0.url?.host == "oauth2.googleapis.com" })
        let cleared = await transport.observedClearedLocalState
        XCTAssertTrue(cleared)
    }

    func testLateRefreshCannotInstallAfterSignOut() async throws {
        let storage = InMemoryOAuthTokenStorage(record: expiredRecord())
        let transport = BlockingOAuthTransport(responses: [discovery()])
        let oauth = session(storage: storage, transport: transport)
        let refresh = Task { try await oauth.accessToken(forceRefresh: false) }
        _ = await transport.waitForTokenRequest()
        await oauth.signOut()
        await transport.releaseNext(body: token(access: "late").body)
        do { _ = try await refresh.value } catch {}
        XCTAssertNil(storage.storedRecord)
    }

    func testLateSaveCannotResurrectGrantAfterSignOut() async throws {
        let storage = DelayedSaveOAuthTokenStorage(record: expiredRecord())
        let transport = BlockingOAuthTransport(responses: [discovery()])
        let browser = CancelSignalingOAuthBrowser()
        let oauth = session(storage: storage, transport: transport, browser: browser)
        let refresh = Task { try await oauth.accessToken(forceRefresh: false) }
        _ = await transport.waitForTokenRequest()
        await transport.releaseNext(body: token(access: "late-save").body)
        await storage.waitForSave()
        let signOut = Task { await oauth.signOut() }
        await browser.waitForCancel()
        await storage.releaseSave()
        _ = await signOut.value
        do { _ = try await refresh.value } catch {}
        let record = await storage.record
        XCTAssertNil(record)
    }

    func testRefreshWaitIsBoundedAndDoesNotUseExpiredToken() async throws {
        let storage = InMemoryOAuthTokenStorage(record: expiredRecord())
        let transport = BlockingOAuthTransport(responses: [discovery()])
        let oauth = session(storage: storage, transport: transport, timeout: 0.01)
        let refresh = Task { try await oauth.accessToken(forceRefresh: false) }
        _ = await transport.waitForTokenRequest()
        do {
            _ = try await refresh.value
            XCTFail("Expected bounded refresh timeout")
        } catch GoogleOAuthError.timeout {}
        XCTAssertEqual(storage.storedRecord?.accessToken, "old")
        await transport.releaseNext(body: token(access: "too-late").body)
        await oauth.cancelPendingOperations()
    }

    func testAuthorizationUsesPKCEOfflineScopeAndOneConsentRetry() async throws {
        let storage = InMemoryOAuthTokenStorage()
        let transport = FakeGoogleTransport(responses: [
            discovery(),
            token(refresh: nil),
            token(access: "authorized", refresh: "refresh-new")
        ])
        let browser = ImmediateOAuthBrowser(redirectURI: redirectURI)
        let oauth = session(storage: storage, transport: transport, browser: browser)
        try await oauth.authorize(forcePrompt: false)
        let urls = await browser.authorizationURLs
        XCTAssertEqual(urls.count, 2)
        let first = URLComponents(url: urls[0], resolvingAgainstBaseURL: false)
        let second = URLComponents(url: urls[1], resolvingAgainstBaseURL: false)
        XCTAssertEqual(first?.queryItems?.first(where: { $0.name == "access_type" })?.value, "offline")
        XCTAssertEqual(first?.queryItems?.first(where: { $0.name == "code_challenge_method" })?.value, "S256")
        XCTAssertNotEqual(first?.queryItems?.first(where: { $0.name == "code_challenge" })?.value, nil)
        XCTAssertNotEqual(first?.queryItems?.first(where: { $0.name == "prompt" })?.value, "consent")
        XCTAssertEqual(second?.queryItems?.first(where: { $0.name == "prompt" })?.value, "consent")
        XCTAssertEqual(storage.storedRecord?.refreshToken, "refresh-new")
    }
}

private extension FakeGoogleResponse {
    init(status: Int = 200, body: Data = Data(), error: Error? = nil) {
        self.init(status: status, body: body, delay: 0, error: error)
    }
}

private extension FakeGoogleResponse {
    static func token(status: Int) -> FakeGoogleResponse {
        FakeGoogleResponse(status: status, body: Data("{}".utf8))
    }
}
