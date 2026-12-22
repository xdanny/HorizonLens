import Foundation
import CryptoKit
import AuthenticationServices
import HorizonLensCore

public enum GoogleOAuthError: Error, Sendable, Equatable {
    case invalidConfiguration(String)
    case authorizationCancelled
    case authorizationFailed(String)
    case missingRefreshToken
    case notAuthorized
    case tokenRejected
    case superseded
    case timeout
    case transport(String)
    case invalidResponse(String)
    case storage(String)
}

public protocol GoogleOAuthSession: AnyObject, Sendable {
    func authorize(forcePrompt: Bool) async throws
    func accessToken(forceRefresh: Bool) async throws -> String
    func signOut() async
    func resume(_ url: URL) async -> Bool
    func cancelPendingOperations() async
}

public extension GoogleOAuthSession {
    /// Optional account metadata used for calendar/source labels and Meet account selection.
    func accountEmail() async -> String? { nil }
}

/// Interactive browser seam. The native implementation uses ASWebAuthenticationSession;
/// tests can supply a fake without launching a browser.
public protocol GoogleOAuthBrowser: Sendable {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
    func cancel() async
}

/// Supplies the AppKit anchor required by ASWebAuthenticationSession. All access is confined to
/// the main actor; an injected provider makes the anchor choice deterministic in app-hosted tests.
@MainActor
public final class GoogleOAuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let windowProvider: (@MainActor () -> NSWindow?)?

    public init(windowProvider: (@MainActor () -> NSWindow?)? = nil) {
        self.windowProvider = windowProvider
        super.init()
    }

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> NSWindow {
        windowProvider?() ?? NSApplication.shared.keyWindow
            ?? NSApplication.shared.windows.first
            ?? NSWindow()
    }
}

/// Owns one authentication session and its continuation on the main actor. Completion and
/// cancellation share a single finished flag, so a late Apple callback cannot resume twice.
@MainActor
private final class GoogleOAuthAuthenticationOperation {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished = false

    func authenticate(
        url: URL,
        callbackScheme: String,
        presentationContext: GoogleOAuthPresentationContext
    ) async throws -> URL {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let authentication = ASWebAuthenticationSession(
                    url: url,
                    callbackURLScheme: callbackScheme
                ) { callbackURL, error in
                    if let error {
                        self.complete(.failure(error))
                    } else if let callbackURL {
                        self.complete(.success(callbackURL))
                    } else {
                        self.complete(.failure(GoogleOAuthError.authorizationFailed("Missing authorization callback")))
                    }
                }
                authentication.presentationContextProvider = presentationContext
                session = authentication
                if !authentication.start() {
                    complete(.failure(GoogleOAuthError.authorizationFailed("Authorization could not be started")))
                }
            }
        }, onCancel: {
            Task { @MainActor in
                self.cancel()
            }
        })
    }

    func complete(_ result: Result<URL, Error>) {
        guard !finished, let continuation else { return }
        finished = true
        self.continuation = nil
        session = nil
        continuation.resume(with: result)
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        session?.cancel()
        session = nil
        continuation?.resume(throwing: GoogleOAuthError.authorizationCancelled)
        continuation = nil
    }
}

/// The facade remains synchronously constructible for the OAuth service. Its private actor owns
/// operation references; the Apple session, presentation context, and continuation are main-actor
/// isolated inside each operation.
public final class SystemGoogleOAuthBrowser: GoogleOAuthBrowser, Sendable {
    private let state = BrowserSessionState()

    public init() {}

    public func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        try await state.authenticate(url: url, callbackScheme: callbackScheme)
    }

    public func cancel() async {
        await state.cancel()
    }
}

private actor BrowserSessionState {
    private var activeOperation: GoogleOAuthAuthenticationOperation?

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        await activeOperation?.cancel()
        let operation = await MainActor.run { GoogleOAuthAuthenticationOperation() }
        activeOperation = operation
        defer {
            if activeOperation === operation { activeOperation = nil }
        }
        let presentationContext = await MainActor.run { GoogleOAuthPresentationContext() }
        do {
            return try await operation.authenticate(
                url: url,
                callbackScheme: callbackScheme,
                presentationContext: presentationContext
            )
        } catch let error as GoogleOAuthError where error == .authorizationCancelled {
            throw error
        } catch {
            throw GoogleOAuthError.authorizationFailed("Authorization was not completed")
        }
    }

    func cancel() async {
        await activeOperation?.cancel()
        activeOperation = nil
    }
}

public final class NativeGoogleOAuthSession: GoogleOAuthSession, Sendable {
    private let service: OAuthService

    public init(
        clientID: String,
        redirectURI: String,
        tokenStorage: any OAuthTokenStorage,
        transport: any GoogleTransport,
        clock: any Clock = LiveClock(),
        browser: (any GoogleOAuthBrowser)? = nil,
        refreshWaitTimeout: TimeInterval = 90
    ) {
        service = OAuthService(
            clientID: clientID,
            redirectURI: redirectURI,
            tokenStorage: tokenStorage,
            transport: transport,
            clock: clock,
            browser: browser ?? SystemGoogleOAuthBrowser(),
            refreshWaitTimeout: refreshWaitTimeout
        )
    }

    public convenience init(
        clientID: String,
        tokenStorage: any OAuthTokenStorage,
        transport: any GoogleTransport,
        clock: any Clock = LiveClock(),
        browser: (any GoogleOAuthBrowser)? = nil,
        refreshWaitTimeout: TimeInterval = 90
    ) {
        let clientNumber = clientID.split(separator: ".").first.map(String.init) ?? clientID
        self.init(
            clientID: clientID,
            redirectURI: "com.googleusercontent.apps.\(clientNumber):/oauthredirect",
            tokenStorage: tokenStorage,
            transport: transport,
            clock: clock,
            browser: browser,
            refreshWaitTimeout: refreshWaitTimeout
        )
    }

    public func authorize(forcePrompt: Bool) async throws {
        try await service.authorize(forcePrompt: forcePrompt)
    }

    public func accessToken(forceRefresh: Bool) async throws -> String {
        try await service.accessToken(forceRefresh: forceRefresh)
    }

    public func signOut() async {
        await service.signOut()
    }

    public func resume(_ url: URL) async -> Bool {
        await service.resume(url)
    }

    public func cancelPendingOperations() async {
        await service.cancelPendingOperations()
    }

    public func accountEmail() async -> String? {
        await service.accountEmail()
    }
}

private struct GoogleDiscovery: Sendable {
    let authorizationEndpoint: URL
    let tokenEndpoint: URL
}

private struct PendingOAuthCallback {
    let state: String
    let continuation: CheckedContinuation<URL, Error>
}

private struct GoogleTokenResponse: Sendable {
    let accessToken: String
    let refreshToken: String?
    let expirationDate: Date?
    let idToken: String?
}

/// Actor-owned OAuth state. Actor reentrancy is intentional: network waits suspend the actor,
/// allowing a forced refresh or sign-out to invalidate an older operation immediately.
private actor OAuthService {
    private let clientID: String
    private let redirectURI: String
    private let tokenStorage: any OAuthTokenStorage
    private let storageExecutor: SerialAsyncExecutor
    private let transport: any GoogleTransport
    private let clock: any Clock
    private let browser: any GoogleOAuthBrowser
    private let refreshWaitTimeout: TimeInterval

    private var loaded = false
    private var record: OAuthTokenRecord?
    private var generation: UInt64 = 0
    private var normalRefreshTask: Task<String, Error>?
    private var normalRefreshGeneration: UInt64?
    private var browserTask: Task<Void, Never>?
    private var pendingCallback: PendingOAuthCallback?
    private var discovery: GoogleDiscovery?
    private var signOutInProgress = false
    private var signOutWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        clientID: String,
        redirectURI: String,
        tokenStorage: any OAuthTokenStorage,
        transport: any GoogleTransport,
        clock: any Clock,
        browser: any GoogleOAuthBrowser,
        refreshWaitTimeout: TimeInterval
    ) {
        self.clientID = clientID
        self.redirectURI = redirectURI
        self.tokenStorage = tokenStorage
        storageExecutor = SerialAsyncExecutor()
        self.transport = transport
        self.clock = clock
        self.browser = browser
        self.refreshWaitTimeout = refreshWaitTimeout
    }

    func authorize(forcePrompt: Bool) async throws {
        await waitForSignOut()
        try await ensureLoaded()
        if !forcePrompt, let current = record, isFresh(current), current.refreshToken != nil {
            return
        }
        let operation = await beginAuthorization()
        let authorized = try await performAuthorization(
            forcePrompt: forcePrompt,
            generation: operation
        )
        try await installAuthorization(authorized, generation: operation)
    }

    func accessToken(forceRefresh: Bool) async throws -> String {
        await waitForSignOut()
        try await ensureLoaded()
        if !forceRefresh, let current = record, isFresh(current) {
            return current.accessToken
        }
        guard let current = record, let refreshToken = current.refreshToken else {
            throw GoogleOAuthError.notAuthorized
        }

        if !forceRefresh, let existing = normalRefreshTask {
            return try await waitForRefresh(existing, generation: normalRefreshGeneration ?? generation)
        }

        generation &+= 1
        let operation = generation
        normalRefreshTask?.cancel()
        normalRefreshTask = nil
        let task = Task {
            do {
                let token = try await self.performRefresh(
                    refreshToken: refreshToken,
                    generation: operation
                )
                self.finishRefresh(generation: operation)
                return token
            } catch {
                self.finishRefresh(generation: operation)
                throw error
            }
        }
        if !forceRefresh {
            normalRefreshTask = task
            normalRefreshGeneration = operation
        }
        return try await waitForRefresh(task, generation: operation)
    }

    func signOut() async {
        if signOutInProgress {
            await waitForSignOut()
            return
        }
        signOutInProgress = true
        defer {
            signOutInProgress = false
            for waiter in signOutWaiters { waiter.resume(returning: ()) }
            signOutWaiters.removeAll()
        }
        // Invalidate first so a late refresh/callback cannot install or clear a newer state.
        generation &+= 1
        normalRefreshTask?.cancel()
        normalRefreshTask = nil
        browserTask?.cancel()
        browserTask = nil
        if let pending = pendingCallback {
            pendingCallback = nil
            pending.continuation.resume(throwing: GoogleOAuthError.authorizationCancelled)
        }
        await browser.cancel()

        // Load persisted state even when this process has no in-memory record.
        if !loaded {
            do { record = try await loadStoredRecord() } catch {}
            loaded = true
        }
        let oldRecord = record
        record = nil
        do { try await deleteStoredRecord() } catch {}

        let tokens = [oldRecord?.accessToken, oldRecord?.refreshToken].compactMap { $0 }
        guard !tokens.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for token in tokens {
                group.addTask {
                    try? await self.revoke(token: token)
                }
            }
        }
    }

    func resume(_ url: URL) async -> Bool {
        guard let pending = pendingCallback,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let state = components.queryItems?.first(where: { $0.name == "state" })?.value,
              state == pending.state else { return false }
        completeCallback(
            .success(url),
            generation: generation,
            state: pending.state
        )
        return true
    }

    func cancelPendingOperations() async {
        generation &+= 1
        normalRefreshTask?.cancel()
        normalRefreshTask = nil
        browserTask?.cancel()
        browserTask = nil
        if let pending = pendingCallback {
            pendingCallback = nil
            pending.continuation.resume(throwing: GoogleOAuthError.authorizationCancelled)
        }
        await browser.cancel()
    }

    func accountEmail() async -> String? {
        await waitForSignOut()
        try? await ensureLoaded()
        return record?.accountEmail
    }

    private func waitForSignOut() async {
        guard signOutInProgress else { return }
        await withCheckedContinuation { signOutWaiters.append($0) }
    }

    private func ensureLoaded() async throws {
        guard !loaded else { return }
        do {
            record = try await loadStoredRecord()
            loaded = true
        } catch {
            throw GoogleOAuthError.storage("OAuth token storage could not be read")
        }
    }

    private func isFresh(_ record: OAuthTokenRecord) -> Bool {
        guard let expiration = record.accessTokenExpirationDate else { return false }
        // Strictly more than 300 seconds: exactly 300 seconds is not fresh.
        return expiration.timeIntervalSince(clock.now) > 300
    }

    private func beginAuthorization() async -> UInt64 {
        generation &+= 1
        normalRefreshTask?.cancel()
        normalRefreshTask = nil
        browserTask?.cancel()
        browserTask = nil
        if let pending = pendingCallback {
            pendingCallback = nil
            pending.continuation.resume(throwing: GoogleOAuthError.authorizationCancelled)
        }
        await browser.cancel()
        return generation
    }

    private func performAuthorization(forcePrompt: Bool, generation: UInt64) async throws -> OAuthTokenRecord {
        var forceConsent = forcePrompt
        for attempt in 0...1 {
            try await throwIfSuperseded(generation)
            let endpoints = try await discover(generation: generation)
            let verifier = Self.randomBase64URL(bytes: 32)
            let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
            let state = Self.randomBase64URL(bytes: 16)
            let authorizationURL = try Self.authorizationURL(
                endpoint: endpoints.authorizationEndpoint,
                clientID: clientID,
                redirectURI: redirectURI,
                state: state,
                challenge: challenge,
                forceConsent: forceConsent
            )
            let callback = try await requestCallback(
                authorizationURL: authorizationURL,
                state: state,
                generation: generation
            )
            try await throwIfSuperseded(generation)
            let code = try Self.callbackCode(callback, expectedState: state)
            let response = try await exchangeCode(
                code: code,
                verifier: verifier,
                endpoints: endpoints,
                generation: generation
            )
            try await throwIfSuperseded(generation)
            guard let refreshToken = response.refreshToken else {
                if attempt == 0 {
                    // Exactly one forced-consent retry, never an unbounded prompt loop.
                    forceConsent = true
                    continue
                }
                throw GoogleOAuthError.missingRefreshToken
            }
            return OAuthTokenRecord(
                accessToken: response.accessToken,
                refreshToken: refreshToken,
                accessTokenExpirationDate: response.expirationDate,
                idToken: response.idToken,
                accountEmail: response.idToken.map(Self.accountEmail(from:)) ?? record?.accountEmail
            )
        }
        throw GoogleOAuthError.missingRefreshToken
    }

    private func requestCallback(
        authorizationURL: URL,
        state: String,
        generation: UInt64
    ) async throws -> URL {
        let scheme = URLComponents(string: redirectURI)?.scheme
            ?? "googleoauth"
        let task = Task {
            do {
                let url = try await self.browser.authenticate(url: authorizationURL, callbackScheme: scheme)
                self.completeCallback(.success(url), generation: generation, state: state)
            } catch {
                self.completeCallback(.failure(error), generation: generation, state: state)
            }
        }
        browserTask = task
        return try await withCheckedThrowingContinuation { continuation in
            pendingCallback = PendingOAuthCallback(state: state, continuation: continuation)
        }
    }

    private func completeCallback(
        _ result: Result<URL, Error>,
        generation: UInt64,
        state: String
    ) {
        guard self.generation == generation,
              let pending = pendingCallback,
              pending.state == state else { return }
        pendingCallback = nil
        browserTask?.cancel()
        browserTask = nil
        pending.continuation.resume(with: result)
    }

    private func discover(generation: UInt64) async throws -> GoogleDiscovery {
        if let discovery { return discovery }
        let url = URL(string: "https://accounts.google.com/.well-known/openid-configuration")!
        let (data, response) = try await Self.data(for: url, transport: transport)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw GoogleOAuthError.transport("OAuth discovery failed")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let issuer = object["issuer"] as? String,
              issuer == "https://accounts.google.com",
              let authorization = object["authorization_endpoint"] as? String,
              let authorizationEndpoint = URL(string: authorization),
              let token = object["token_endpoint"] as? String,
              let tokenEndpoint = URL(string: token) else {
            throw GoogleOAuthError.invalidResponse("Invalid Google OAuth discovery document")
        }
        try await throwIfSuperseded(generation)
        let result = GoogleDiscovery(authorizationEndpoint: authorizationEndpoint, tokenEndpoint: tokenEndpoint)
        discovery = result
        return result
    }

    private func exchangeCode(
        code: String,
        verifier: String,
        endpoints: GoogleDiscovery,
        generation: UInt64
    ) async throws -> GoogleTokenResponse {
        let body = Self.form([
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code"
        ])
        let (data, response) = try await Self.formRequest(
            url: endpoints.tokenEndpoint,
            body: body,
            transport: transport
        )
        try await throwIfSuperseded(generation)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            // An authorization-code exchange failure does not revoke an existing grant.
            throw GoogleOAuthError.authorizationFailed("Google authorization code was rejected")
        }
        return try Self.tokenResponse(data: data, now: clock.now)
    }

    private func performRefresh(refreshToken: String, generation: UInt64) async throws -> String {
        let endpoints = try await discover(generation: generation)
        let body = Self.form([
            "client_id": clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ])
        let (data, response) = try await Self.formRequest(
            url: endpoints.tokenEndpoint,
            body: body,
            transport: transport
        )
        try await throwIfSuperseded(generation)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleOAuthError.transport("Invalid token endpoint response")
        }
        if http.statusCode == 400 || http.statusCode == 401 {
            // Only a confirmed token-endpoint rejection deletes the reusable grant.
            guard self.generation == generation else { throw GoogleOAuthError.superseded }
            record = nil
            loaded = true
            do { try await deleteStoredRecord(ifGeneration: generation) } catch {}
            try await throwIfSuperseded(generation)
            throw GoogleOAuthError.tokenRejected
        }
        guard (200..<300).contains(http.statusCode) else {
            // Network, server, and malformed responses preserve the stored grant.
            throw GoogleOAuthError.transport("Google token refresh failed")
        }
        let responseTokens = try Self.tokenResponse(data: data, now: clock.now)
        let refreshed = OAuthTokenRecord(
            accessToken: responseTokens.accessToken,
            refreshToken: responseTokens.refreshToken ?? refreshToken,
            accessTokenExpirationDate: responseTokens.expirationDate,
            idToken: responseTokens.idToken ?? record?.idToken,
            accountEmail: responseTokens.idToken.map(Self.accountEmail(from:)) ?? record?.accountEmail
        )
        try await installRefreshedRecord(refreshed, generation: generation)
        try await throwIfSuperseded(generation)
        return refreshed.accessToken
    }

    private func installRefreshedRecord(_ newRecord: OAuthTokenRecord, generation: UInt64) async throws {
        guard self.generation == generation else { throw GoogleOAuthError.superseded }
        do {
            try await saveStoredRecord(newRecord, ifGeneration: generation)
        } catch let error as GoogleOAuthError {
            if error == .superseded { throw error }
            throw GoogleOAuthError.storage("OAuth token storage could not be written")
        } catch {
            throw GoogleOAuthError.storage("OAuth token storage could not be written")
        }
        guard self.generation == generation else { throw GoogleOAuthError.superseded }
        record = newRecord
        loaded = true
    }

    private func installAuthorization(_ newRecord: OAuthTokenRecord, generation: UInt64) async throws {
        guard self.generation == generation else { throw GoogleOAuthError.superseded }
        do {
            try await saveStoredRecord(newRecord, ifGeneration: generation)
        } catch let error as GoogleOAuthError {
            if error == .superseded { throw error }
            throw GoogleOAuthError.storage("OAuth token storage could not be written")
        } catch {
            throw GoogleOAuthError.storage("OAuth token storage could not be written")
        }
        guard self.generation == generation else { throw GoogleOAuthError.superseded }
        record = newRecord
        loaded = true
    }

    private func finishRefresh(generation: UInt64) {
        guard self.generation == generation else { return }
        normalRefreshTask = nil
        normalRefreshGeneration = nil
    }

    private func waitForRefresh(_ task: Task<String, Error>, generation: UInt64) async throws -> String {
        do {
            return try await withTimeout(refreshWaitTimeout) {
                try await task.value
            }
        } catch AsyncSupportError.timeout {
            if self.generation == generation {
                self.generation &+= 1
                normalRefreshTask?.cancel()
                normalRefreshTask = nil
                normalRefreshGeneration = nil
            }
            throw GoogleOAuthError.timeout
        } catch let error as GoogleOAuthError {
            throw error
        } catch is CancellationError {
            throw GoogleOAuthError.superseded
        } catch {
            throw GoogleOAuthError.transport("Google token refresh failed")
        }
    }

    private func loadStoredRecord() async throws -> OAuthTokenRecord? {
        let storage = tokenStorage
        return try await storageExecutor.perform { try await storage.load() }
    }

    private func saveStoredRecord(_ newRecord: OAuthTokenRecord, ifGeneration generation: UInt64? = nil) async throws {
        let storage = tokenStorage
        try await storageExecutor.perform {
            if let generation { try await self.throwIfSuperseded(generation) }
            try await storage.save(newRecord)
        }
    }

    private func deleteStoredRecord(ifGeneration generation: UInt64? = nil) async throws {
        let storage = tokenStorage
        try await storageExecutor.perform {
            if let generation { try await self.throwIfSuperseded(generation) }
            try await storage.delete()
        }
    }

    private func throwIfSuperseded(_ operation: UInt64) async throws {
        guard generation == operation else { throw GoogleOAuthError.superseded }
    }

    private func revoke(token: String) async throws {
        let body = Self.form(["token": token])
        let url = URL(string: "https://oauth2.googleapis.com/revoke")!
        _ = try await Self.formRequest(url: url, body: body, transport: transport)
    }

    private static func data(for url: URL, transport: any GoogleTransport) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            return try await transport.data(for: request)
        } catch {
            throw GoogleOAuthError.transport("Google OAuth network request failed")
        }
    }

    private static func formRequest(
        url: URL,
        body: Data,
        transport: any GoogleTransport
    ) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            return try await transport.data(for: request)
        } catch {
            throw GoogleOAuthError.transport("Google OAuth network request failed")
        }
    }

    private static func tokenResponse(data: Data, now: Date) throws -> GoogleTokenResponse {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = object["access_token"] as? String,
              !accessToken.isEmpty else {
            throw GoogleOAuthError.invalidResponse("Missing Google access token")
        }
        let refreshToken = (object["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let idToken = (object["id_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let expiresIn = (object["expires_in"] as? NSNumber)?.doubleValue
        let expiration = expiresIn.map { now.addingTimeInterval($0) }
        return GoogleTokenResponse(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expirationDate: expiration,
            idToken: idToken
        )
    }

    private static func authorizationURL(
        endpoint: URL,
        clientID: String,
        redirectURI: String,
        state: String,
        challenge: String,
        forceConsent: Bool
    ) throws -> URL {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw GoogleOAuthError.invalidConfiguration("Invalid authorization endpoint")
        }
        var parameters = [
            "client_id": clientID,
            "redirect_uri": redirectURI,
            "response_type": "code",
            "scope": "email https://www.googleapis.com/auth/calendar.calendarlist.readonly https://www.googleapis.com/auth/calendar.events.readonly",
            "access_type": "offline",
            "state": state,
            "code_challenge": challenge,
            "code_challenge_method": "S256"
        ]
        if forceConsent { parameters["prompt"] = "consent" }
        let query = parameters.map { "\(GoogleCalendarPagination.percentEncode($0.key))=\(GoogleCalendarPagination.percentEncode($0.value))" }
        let existing = components.percentEncodedQuery.map { [$0] + query }?.joined(separator: "&") ?? query.joined(separator: "&")
        components.percentEncodedQuery = existing
        guard let result = components.url else {
            throw GoogleOAuthError.invalidConfiguration("Invalid authorization URL")
        }
        return result
    }

    private static func callbackCode(_ url: URL, expectedState: String) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              items.contains(where: { $0.name == "state" && $0.value == expectedState }),
              let code = items.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else {
            throw GoogleOAuthError.authorizationFailed("Invalid authorization callback")
        }
        return code
    }

    private static func form(_ values: [String: String]) -> Data {
        let body = values.map { "\(GoogleCalendarPagination.percentEncode($0.key))=\(GoogleCalendarPagination.percentEncode($0.value))" }
            .sorted()
            .joined(separator: "&")
        return Data(body.utf8)
    }

    private static func randomBase64URL(bytes: Int) -> String {
        let data = Data((0..<bytes).map { _ in UInt8.random(in: UInt8.min...UInt8.max) })
        return base64URL(data)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func accountEmail(from idToken: String) -> String? {
        let pieces = idToken.split(separator: ".")
        guard pieces.count >= 2 else { return nil }
        var base64 = String(pieces[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64.append(String(repeating: "=", count: (4 - base64.count % 4) % 4))
        guard let data = Data(base64Encoded: base64),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["email"] as? String
    }
}
