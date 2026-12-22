import Foundation

public protocol GoogleTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

public final class URLSessionGoogleTransport: GoogleTransport, Sendable {
    public let session: URLSession

    public init(session: URLSession) {
        self.session = session
    }

    public init(configuration: URLSessionConfiguration) {
        session = URLSession(configuration: configuration)
    }

    public convenience init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        self.init(configuration: configuration)
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

public enum GoogleCalendarError: Error, Sendable, Equatable {
    case authenticationRequired
    case forbiddenCalendar(String)
    case quotaExceeded
    case httpStatus(Int)
    case malformedResponse(String)
    case paginationCycle(String)
    case emptyCalendarInventory
    case notAuthorized
    case cancelled
    case timeout
    case transport(String)
}

public enum GoogleHTTPStatus: Sendable, Equatable {
    case success
    case unauthorized
    case forbidden(quota: Bool)
    case rateLimited
    case other(Int)
    case invalidResponse
}

public enum GoogleCalendarPolicy {
    public static let quotaReasons: Set<String> = [
        "rateLimitExceeded",
        "userRateLimitExceeded",
        "quotaExceeded"
    ]

    public static func classify(statusCode: Int, data: Data?) -> GoogleHTTPStatus {
        if (200..<300).contains(statusCode) { return .success }
        if statusCode == 401 { return .unauthorized }
        if statusCode == 429 { return .rateLimited }
        if statusCode == 403 { return .forbidden(quota: isQuotaError(data: data)) }
        return .other(statusCode)
    }

    public static func shouldRefresh(statusCode: Int, data: Data?) -> Bool {
        switch classify(statusCode: statusCode, data: data) {
        case .unauthorized, .forbidden(quota: false): return true
        default: return false
        }
    }

    public static func isQuota403(statusCode: Int, data: Data?) -> Bool {
        statusCode == 403 && isQuotaError(data: data)
    }

    public static func isQuotaError(data: Data?) -> Bool {
        guard let data else { return false }
        return errorReasons(data: data).contains { quotaReasons.contains($0) }
    }

    public static func errorReasons(data: Data?) -> [String] {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any],
              let errors = error["errors"] as? [[String: Any]] else { return [] }
        return errors.compactMap { $0["reason"] as? String }
    }
}

public enum GooglePayloadKind: String, Sendable {
    case calendarList
    case events
}

/// JSON objects are immutable after parsing and are used only inside the provider adapter.
public struct GooglePage: @unchecked Sendable {
    public let items: [[String: Any]]
    public let nextPageToken: String?

    public init(items: [[String: Any]], nextPageToken: String? = nil) {
        self.items = items
        self.nextPageToken = nextPageToken
    }
}

public enum GoogleCalendarPagination {
    public static func parsePage(_ data: Data, kind: GooglePayloadKind) throws -> GooglePage {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleCalendarError.malformedResponse("Expected a Google JSON object")
        }
        let responseKind = object["kind"] as? String
        if let responseKind, !isKind(responseKind, for: kind) {
            throw GoogleCalendarError.malformedResponse("Unexpected Google response kind")
        }

        let nextToken: String?
        if let rawToken = object["nextPageToken"] {
            guard let token = rawToken as? String else {
                throw GoogleCalendarError.malformedResponse("nextPageToken must be a string")
            }
            nextToken = token.isEmpty ? nil : token
        } else {
            nextToken = nil
        }

        guard let rawItems = object["items"] else {
            // An omitted items array is valid only for the corresponding Google list kind.
            guard let responseKind, isKind(responseKind, for: kind) else {
                throw GoogleCalendarError.malformedResponse("Missing Google items array")
            }
            return GooglePage(items: [], nextPageToken: nextToken)
        }
        guard let values = rawItems as? [Any] else {
            throw GoogleCalendarError.malformedResponse("Google items must be an array")
        }
        var items: [[String: Any]] = []
        for value in values {
            guard let item = value as? [String: Any] else {
                throw GoogleCalendarError.malformedResponse("Google item must be an object")
            }
            items.append(item)
        }
        return GooglePage(items: items, nextPageToken: nextToken)
    }

    /// Rebuild only the raw pageToken pair. Other query bytes (including an existing `%2B`,
    /// `+`, ordering, and duplicate non-pageToken keys) are preserved verbatim.
    public static func nextURL(original: URL, nextPageToken: String) -> URL {
        guard var components = URLComponents(url: original, resolvingAgainstBaseURL: false),
              let rawQuery = components.percentEncodedQuery else {
            var components = URLComponents(url: original, resolvingAgainstBaseURL: false)
            components?.percentEncodedQuery = "pageToken=\(percentEncode(nextPageToken))"
            return components?.url ?? original
        }
        var preserved: [String] = []
        for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: false).map(String.init) {
            let key = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? pair
            if (key.removingPercentEncoding ?? key) == "pageToken" { continue }
            preserved.append(pair)
        }
        preserved.append("pageToken=\(percentEncode(nextPageToken))")
        components.percentEncodedQuery = preserved.joined(separator: "&")
        return components.url ?? original
    }

    public static func nextPageURL(original: URL, nextPageToken: String) -> URL {
        nextURL(original: original, nextPageToken: nextPageToken)
    }

    public static func percentEncode(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func isKind(_ value: String, for kind: GooglePayloadKind) -> Bool {
        switch kind {
        case .calendarList:
            return value == "calendar#calendarList" || value == "calendarList"
        case .events:
            return value == "calendar#events" || value == "events"
        }
    }
}
