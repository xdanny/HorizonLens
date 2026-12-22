import Foundation
import XCTest
@testable import HorizonLensCore
@testable import HorizonLensProviders

final class ProviderStorageTests: XCTestCase {
    func testOAuthRecordCodableSchemaIncludesNullFieldsAndRoundTrips() throws {
        let expiration = Date(timeIntervalSince1970: 1_700_000_300)
        let record = OAuthTokenRecord(
            accessToken: "access",
            refreshToken: "refresh",
            accessTokenExpirationDate: expiration,
            idToken: nil,
            accountEmail: "user@example.com"
        )
        let data = try JSONEncoder().encode(record)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["accessToken"] as? String, "access")
        XCTAssertEqual(object["refreshToken"] as? String, "refresh")
        XCTAssertTrue(object["accessTokenExpirationDate"] is String)
        XCTAssertTrue(object["idToken"] is NSNull)
        XCTAssertEqual(object["accountEmail"] as? String, "user@example.com")

        let decoded = try JSONDecoder().decode(OAuthTokenRecord.self, from: data)
        XCTAssertEqual(decoded, record)
        XCTAssertEqual(decoded.accessTokenExpirationDate, expiration)
    }

    func testInMemoryOAuthTokenStorageSupportsLoadSaveAndDelete() async throws {
        let storage = InMemoryOAuthTokenStorage()
        let initial = try await storage.load()
        XCTAssertNil(initial)
        let record = OAuthTokenRecord(accessToken: "access", refreshToken: "refresh")
        try await storage.save(record)
        let loaded = try await storage.load()
        XCTAssertEqual(loaded, record)
        try await storage.delete()
        let deleted = try await storage.load()
        XCTAssertNil(deleted)
    }
}
