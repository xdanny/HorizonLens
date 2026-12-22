import Foundation

public enum HorizonLensURLRoute: Equatable, Sendable {
    case preferences
    case ignored
    case oauthCallback(URL)
}

/// URL policy is pure; the app-facing router only forwards the resulting action.
public struct URLRouter {
    public init() {}

    public static func route(for url: URL) -> HorizonLensURLRoute {
        guard let scheme = url.scheme?.lowercased() else { return .ignored }
        if scheme == "horizonlens" {
            return url.host?.lowercased() == "preferences" ? .preferences : .ignored
        }
        return .oauthCallback(url)
    }

    public func route(_ url: URL) -> HorizonLensURLRoute {
        Self.route(for: url)
    }
}

@MainActor
public final class AppURLRouter {
    private weak var app: AppController?
    private let policy = URLRouter()

    public init(app: AppController) {
        self.app = app
    }

    public func handle(_ url: URL) async {
        switch policy.route(url) {
        case .preferences:
            app?.openSettings()
        case .ignored:
            break
        case .oauthCallback(let callbackURL):
            await app?.handleURL(callbackURL)
        }
    }
}
