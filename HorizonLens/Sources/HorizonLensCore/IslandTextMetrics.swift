import AppKit
import Foundation

/// Text measurement shared by the agenda layout and its regression tests. Keeping the
/// measurement in Core makes the 12-hour/24-hour clipping policy deterministic in tests.
private final class LocalizedTimeWidthCache: @unchecked Sendable {
    let lock = NSLock()
    var values: [String: CGFloat] = [:]
}

public enum IslandTextMetrics {
    private static let localizedTimeWidthCache = LocalizedTimeWidthCache()

    public static func localizedTimeColumnWidth(
        timeFormat: TimeFormat,
        locale: Locale = .current
    ) -> CGFloat {
        let key = "\(locale.identifier)|\(timeFormat.rawValue)"
        localizedTimeWidthCache.lock.lock()
        defer { localizedTimeWidthCache.lock.unlock() }
        if let cached = localizedTimeWidthCache.values[key] { return cached }

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = timeFormat == .twelveHour ? "h:mm a" : "HH:mm"
        let calendar = Calendar(identifier: .gregorian)
        let samples = [
            calendar.date(bySettingHour: 11, minute: 59, second: 0, of: Date())!,
            calendar.date(bySettingHour: 23, minute: 59, second: 0, of: Date())!
        ].map { formatter.string(from: $0) }
        let fallback = timeFormat == .twelveHour ? "11:59 PM" : "23:59"
        let widest = (samples + [fallback]).map { measuredWidth($0, font: timeFont) }.max() ?? 0
        let width = ceil(widest) + 4
        localizedTimeWidthCache.values[key] = width
        return width
    }

    public static func measuredWidth(_ string: String, font: NSFont = timeFont) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        return NSAttributedString(string: string, attributes: attributes).size().width
    }

    public static var timeFont: NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    }
}
