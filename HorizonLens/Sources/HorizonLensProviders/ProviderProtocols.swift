import Foundation
import HorizonLensCore
#if canImport(Security)
import Security
#endif

/// A calendar source whose work can be cancelled and whose results cross actor boundaries.
public protocol CalendarProvider: Sendable {
    var id: CalendarProviderID { get }
    func refreshSources() async
    func fetchCalendars() async throws -> [CalendarModel]
    func fetchEvents(
        for calendars: [CalendarModel],
        from: Date,
        to: Date
    ) async throws -> [EventModel]
    func cancelPendingOperations() async
}

public protocol InteractiveCalendarProvider: CalendarProvider {
    func signIn(forcePrompt: Bool) async throws
    func signOut() async
    func resumeAuthorization(_ url: URL) async -> Bool
}

/// The small, Codable replacement for an archived third-party OAuth state object.
public struct OAuthTokenRecord: Codable, Hashable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let accessTokenExpirationDate: Date?
    public let idToken: String?
    public let accountEmail: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        accessTokenExpirationDate: Date? = nil,
        idToken: String? = nil,
        accountEmail: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.accessTokenExpirationDate = accessTokenExpirationDate
        self.idToken = idToken
        self.accountEmail = accountEmail
    }

    private enum CodingKeys: String, CodingKey {
        case accessToken, refreshToken, accessTokenExpirationDate, idToken, accountEmail
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decode(String.self, forKey: .accessToken)
        refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken)
        idToken = try container.decodeIfPresent(String.self, forKey: .idToken)
        accountEmail = try container.decodeIfPresent(String.self, forKey: .accountEmail)
        if let value = try container.decodeIfPresent(String.self, forKey: .accessTokenExpirationDate) {
            accessTokenExpirationDate = Self.decodeDate(value)
        } else {
            accessTokenExpirationDate = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encode(refreshToken, forKey: .refreshToken)
        try container.encode(idToken, forKey: .idToken)
        try container.encode(accountEmail, forKey: .accountEmail)
        if let accessTokenExpirationDate {
            try container.encode(Self.encodeDate(accessTokenExpirationDate), forKey: .accessTokenExpirationDate)
        } else {
            try container.encodeNil(forKey: .accessTokenExpirationDate)
        }
    }

    private static func encodeDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func decodeDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let ordinary = ISO8601DateFormatter()
        ordinary.formatOptions = [.withInternetDateTime]
        return ordinary.date(from: value)
    }
}

public protocol OAuthTokenStorage: Sendable {
    func load() async throws -> OAuthTokenRecord?
    func save(_ record: OAuthTokenRecord) async throws
    func delete() async throws
}

public enum KeychainOAuthTokenStorageError: Error, Sendable {
    case read(OSStatus)
    case write(OSStatus)
    case delete(OSStatus)
    case invalidRecord
}

/// Generic-password Keychain storage. Token values are never included in errors or logs.
public final class KeychainOAuthTokenStorage: OAuthTokenStorage, Sendable {
    public let service: String
    public let account: String

    public init(service: String, account: String = "Google OAuth") {
        self.service = service
        self.account = account
    }

    public func load() async throws -> OAuthTokenRecord? {
        try loadSynchronously()
    }

    public func save(_ record: OAuthTokenRecord) async throws {
        try saveSynchronously(record)
    }

    public func delete() async throws {
        try deleteSynchronously()
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func loadSynchronously() throws -> OAuthTokenRecord? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw KeychainOAuthTokenStorageError.read(status)
        }
        guard let data = result as? Data else {
            throw KeychainOAuthTokenStorageError.invalidRecord
        }
        do {
            return try JSONDecoder().decode(OAuthTokenRecord.self, from: data)
        } catch {
            throw KeychainOAuthTokenStorageError.invalidRecord
        }
    }

    private func saveSynchronously(_ record: OAuthTokenRecord) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(record)
        } catch {
            throw KeychainOAuthTokenStorageError.invalidRecord
        }
        let updateQuery = query
        let attributes = [kSecValueData as String: data] as [String: Any]
        let updateStatus = SecItemUpdate(updateQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainOAuthTokenStorageError.write(updateStatus)
        }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainOAuthTokenStorageError.write(addStatus)
        }
    }

    private func deleteSynchronously() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw KeychainOAuthTokenStorageError.delete(status)
        }
    }
}

/// A lock-protected storage implementation for hostless tests and previews.
public final class InMemoryOAuthTokenStorage: OAuthTokenStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var record: OAuthTokenRecord?

    public init(record: OAuthTokenRecord? = nil) {
        self.record = record
    }

    public var storedRecord: OAuthTokenRecord? {
        getSync { record }
    }

    public func load() async throws -> OAuthTokenRecord? {
        getSync { record }
    }

    public func save(_ newRecord: OAuthTokenRecord) async throws {
        setSync(newRecord)
    }

    public func delete() async throws {
        setSync(nil)
    }

    private func getSync<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func setSync(_ newRecord: OAuthTokenRecord?) {
        lock.lock()
        record = newRecord
        lock.unlock()
    }
}
