import Foundation

/// Resolves strings from an injected bundle. There is deliberately no process-wide mutable
/// localization singleton: the composition root owns the service and passes it to each view.
@MainActor
public final class LocalizationService {
    public let bundle: Bundle
    public var language: AppLanguage
    private let preferredLanguages: [String]
    private let searchBundles: [Bundle]

    public init(
        bundle: Bundle = .main,
        language: AppLanguage = .system,
        preferredLanguages: [String]? = nil
    ) {
        self.bundle = bundle
        self.language = language
        self.preferredLanguages = preferredLanguages ?? Locale.preferredLanguages
        if bundle == .main {
            var candidates: [Bundle] = [bundle]
            if let packaged = Self.packagedResourceBundle(for: bundle), packaged != bundle {
                candidates.append(packaged)
            } else if !Self.hasLocalizableStrings(in: bundle), Bundle.module != bundle {
                candidates.append(Bundle.module)
            }
            searchBundles = candidates
        } else {
            searchBundles = [bundle]
        }
    }

    private static func packagedResourceBundle(for mainBundle: Bundle) -> Bundle? {
        let bundleName = "HorizonLens_HorizonLensCore.bundle"
        let candidateURLs = [
            mainBundle.resourceURL?.appendingPathComponent(bundleName),
            mainBundle.bundleURL.appendingPathComponent(bundleName)
        ]
        for url in candidateURLs {
            if let url, let found = Bundle(url: url) {
                return found
            }
        }
        return nil
    }

    private static func hasLocalizableStrings(in bundle: Bundle) -> Bool {
        bundle.path(
            forResource: "Localizable",
            ofType: "strings",
            inDirectory: nil,
            forLocalization: "en"
        ) != nil
    }

    /// The bundle localization used for an explicit language. In particular, Ukrainian is `uk`,
    /// never the historical `ua`/`uk.lproj` mismatch.
    public static func bundleLocalizationIdentifier(for language: AppLanguage) -> String {
        language.rawValue
    }

    public var localeIdentifier: String {
        Self.bundleLocalizationIdentifier(for: language)
    }

    public func localizedString(forKey key: String) -> String {
        for locale in candidateLocales {
            for candidateBundle in searchBundles {
                if let value = Self.value(forKey: key, locale: locale, in: candidateBundle) {
                    return value
                }
            }
        }
        if language != .english {
            for candidateBundle in searchBundles {
                if let value = Self.value(forKey: key, locale: "en", in: candidateBundle) {
                    return value
                }
            }
        }
        return key
    }

    public func localizedString(forKey key: String, fallback: String) -> String {
        let value = localizedString(forKey: key)
        return value == key ? fallback : value
    }

    public func string(forKey key: String) -> String {
        localizedString(forKey: key)
    }

    private var candidateLocales: [String] {
        var result: [String] = []
        func append(_ locale: String) {
            let normalized = Self.normalizedLocale(locale)
            if !result.contains(normalized) { result.append(normalized) }
        }
        if language == .system {
            for preferred in preferredLanguages {
                append(preferred)
                let components = preferred.split(separator: "-", omittingEmptySubsequences: true)
                if components.count > 1 { append(String(components[0])) }
            }
            if result.isEmpty { append(Locale.current.identifier) }
        } else {
            append(Self.bundleLocalizationIdentifier(for: language))
        }
        return result
    }

    private static func value(forKey key: String, locale: String, in bundle: Bundle) -> String? {
        guard let path = bundle.path(
            forResource: "Localizable",
            ofType: "strings",
            inDirectory: nil,
            forLocalization: locale
        ), let dictionary = NSDictionary(contentsOf: URL(fileURLWithPath: path)) as? [String: String] else {
            return nil
        }
        return dictionary[key]
    }

    private static func normalizedLocale(_ locale: String) -> String {
        let replaced = locale.replacingOccurrences(of: "_", with: "-")
        // Accept the old typo as an input alias while always emitting the correct `uk` bundle.
        if replaced.lowercased() == "ua" || replaced.lowercased().hasPrefix("ua-") {
            return "uk" + replaced.dropFirst(2)
        }
        return replaced
    }
}
