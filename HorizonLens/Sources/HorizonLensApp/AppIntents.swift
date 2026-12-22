import Foundation
import AppKit
@preconcurrency import AppIntents
import HorizonLensCore

/// Kept available on macOS 12 for formatting/tests; its AppEnum conformance is gated to 13+.
public enum EventDetailsTypeAppEnum: String, CaseIterable, Hashable, Sendable {
    case title
    case startDate
    case endDate
    case meetingLink
    case meetingService
    case calendarTitle
    case url
    case notes
    case location
    case attendees

    public var displayName: String {
        switch self {
        case .title: return "Title"
        case .startDate: return "Start time"
        case .endDate: return "End time"
        case .meetingLink: return "Meeting link"
        case .meetingService: return "Meeting service"
        case .calendarTitle: return "Calendar"
        case .url: return "Event URL"
        case .notes: return "Notes"
        case .location: return "Location"
        case .attendees: return "Attendees"
        }
    }
}

@available(macOS 13.0, *)
extension EventDetailsTypeAppEnum: AppEnum {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation { "Event Field" }
    public static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        Dictionary(uniqueKeysWithValues: Self.allCases.map { ($0, DisplayRepresentation(title: LocalizedStringResource(stringLiteral: $0.displayName))) })
    }
}

public enum EventDetailsFormatter {
    public static func string(for field: EventDetailsTypeAppEnum, event: EventModel) -> String {
        switch field {
        case .title:
            return event.title ?? ""
        case .startDate:
            return Self.dateString(event.startDate)
        case .endDate:
            return Self.dateString(event.endDate)
        case .meetingLink:
            return event.meetingLink?.url.absoluteString ?? ""
        case .meetingService:
            guard let service = event.meetingLink?.service else { return "" }
            return MeetingProviderCatalog.provider(for: service)?.displayName ?? "Meeting"
        case .calendarTitle:
            return event.calendar.title
        case .url:
            return event.url?.absoluteString ?? event.meetingLink?.url.absoluteString ?? ""
        case .notes:
            return event.notes ?? ""
        case .location:
            return event.location ?? ""
        case .attendees:
            return attendeesString(event.attendees)
        }
    }

    public static func attendeesString(_ attendees: [EventAttendee]) -> String {
        attendees.map { attendee in
            "\(attendee.name) <\(attendee.email ?? "unknown")>"
        }.joined(separator: ", ")
    }

    private static func dateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

@MainActor
public protocol AppIntentBridgeProviding: AnyObject {
    var intentBridge: AppIntentRuntimeBridge? { get }
}

/// A short-lived, weak runtime bridge. Intents ask the app delegate for it for each request;
/// no process-wide mutable controller or intent singleton is retained.
@MainActor
public final class AppIntentRuntimeBridge {
    private weak var app: AppController?

    public init(app: AppController) {
        self.app = app
    }

    public static func current() -> AppIntentRuntimeBridge? {
        guard let provider = NSApp.delegate as? (any AppIntentBridgeProviding) else { return nil }
        return provider.intentBridge
    }

    public var nearestEvent: EventModel? { app?.nextEvent }

    public func details(for field: EventDetailsTypeAppEnum) -> String? {
        guard let event = nearestEvent else { return nil }
        return EventDetailsFormatter.string(for: field, event: event)
    }

    public func joinNearest() async {
        guard let event = app?.nextEvent else { return }
        await app?.join(event)
    }

    public func dismissNearest() async {
        await app?.dismissNearest()
    }
}

/// Moves an intent request onto the app's main actor without exposing AppController to the
/// nonisolated AppIntent protocol witness.
enum AppIntentMainActorRunner {
    static func run<T: Sendable>(
        _ work: @escaping @MainActor (AppIntentRuntimeBridge) async -> T
    ) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            Task { @MainActor in
                guard let bridge = AppIntentRuntimeBridge.current() else {
                    continuation.resume(returning: nil)
                    return
                }
                let result = await work(bridge)
                continuation.resume(returning: result)
            }
        }
    }
}

@available(macOS 13.0, *)
public struct GetNearestEventDetailsIntent: AppIntent {
    @Parameter(title: "Field")
    public var field: EventDetailsTypeAppEnum?

    public init() {}
    public static var title: LocalizedStringResource { "Get Nearest Event Details" }

    public func perform() async throws -> some IntentResult & ReturnsValue<String?> {
        let value = await AppIntentMainActorRunner.run { bridge in
            bridge.details(for: field ?? .title)
        } ?? nil
        return .result(value: value)
    }
}

@available(macOS 13.0, *)
public struct JoinNearestMeetingIntent: AppIntent {
    public init() {}
    public static var title: LocalizedStringResource { "Join Nearest Meeting" }

    public func perform() async throws -> some IntentResult {
        _ = await AppIntentMainActorRunner.run { bridge in
            await bridge.joinNearest()
        }
        return .result()
    }
}

@available(macOS 13.0, *)
public struct DismissNearestMeetingIntent: AppIntent {
    public init() {}
    public static var title: LocalizedStringResource { "Dismiss Nearest Meeting" }

    public func perform() async throws -> some IntentResult {
        _ = await AppIntentMainActorRunner.run { bridge in
            await bridge.dismissNearest()
        }
        return .result()
    }
}
