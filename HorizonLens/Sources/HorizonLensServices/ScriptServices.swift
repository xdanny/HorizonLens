@preconcurrency import Foundation
import AppKit
import HorizonLensCore

public enum AppleScriptValue: Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case date(Date)
    case int32(Int32)

    var foundationValue: Any {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value
        case .date(let value): return value
        case .int32(let value): return value
        }
    }

    var descriptor: NSAppleEventDescriptor {
        switch self {
        case .string(let value): return NSAppleEventDescriptor(string: value)
        case .bool(let value): return NSAppleEventDescriptor(boolean: value)
        case .date(let value): return NSAppleEventDescriptor(date: value)
        case .int32(let value): return NSAppleEventDescriptor(int32: value)
        }
    }
}

public struct AppleScriptPayload: Equatable, Sendable {
    public let values: [AppleScriptValue]

    public init(event: EventModel) {
        let attendeeText = event.attendees.map { attendee in
            "\(attendee.name) <\(attendee.email ?? "unknown")>"
        }.joined(separator: ", ")
        values = [
            .string(event.scriptIdentifier),
            .string(event.title ?? ""),
            .bool(event.isAllDay),
            .date(event.startDate),
            .date(event.endDate),
            .string(event.location ?? "EMPTY"),
            .bool(event.recurrent),
            .int32(Int32(event.attendees.count)),
            .string(event.meetingLink?.url.absoluteString ?? "EMPTY"),
            .string(event.meetingLink?.service?.rawValue ?? "EMPTY"),
            .string(event.notes ?? "EMPTY"),
            .string(event.calendar.title),
            .string(event.calendar.source),
            .string(attendeeText)
        ]
    }

    public var count: Int { values.count }
}

public enum ScriptRunnerError: Error, Equatable, Sendable {
    case missingScript(String)
    case invalidDirectory(String)
    case execution(String)
    case reported
}

@MainActor
public protocol AppleScriptTaskExecuting: AnyObject, Sendable {
    func execute(
        scriptURL: URL,
        subroutine: String,
        parameters: [AppleScriptValue]
    ) async throws
}

@MainActor
public final class NSUserAppleScriptTaskExecutor: AppleScriptTaskExecuting {
    public init() {}

    public func execute(
        scriptURL: URL,
        subroutine: String,
        parameters: [AppleScriptValue]
    ) async throws {
        let task = try NSUserAppleScriptTask(url: scriptURL)
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: Self.fourCharacterCode("aevt"),
            eventID: Self.fourCharacterCode("odoc"),
            targetDescriptor: nil,
            returnID: 0,
            transactionID: 0
        )
        let arguments = NSAppleEventDescriptor.list()
        let values = [AppleScriptValue.string(subroutine)] + parameters
        for value in values {
            arguments.insert(value.descriptor, at: 0)
        }
        event.setParam(arguments, forKeyword: Self.fourCharacterCode("----"))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.execute(
                withAppleEvent: event,
                completionHandler: { _, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            )
        }
    }

    private static func fourCharacterCode(_ value: String) -> UInt32 {
        let bytes = Array(value.utf8)
        guard bytes.count == 4 else { return 0 }
        return UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16
            | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
    }
}

@MainActor
public protocol ScriptRunning: AnyObject, Sendable {
    func run(eventStart event: EventModel) async throws
    func runJoinScript(ifConfigured event: EventModel) async throws
}

@MainActor
public final class AppleScriptRunner: ScriptRunning {
    private let taskExecutor: any AppleScriptTaskExecuting
    private let messageCenter: any AppMessageCenter
    private let applicationScriptsDirectory: URL?
    private var joinScriptLocation: URL?
    private var joinScriptEnabled: Bool

    public init(
        taskExecutor: (any AppleScriptTaskExecuting)? = nil,
        messageCenter: (any AppMessageCenter)? = nil,
        applicationScriptsDirectory: URL? = nil,
        joinScriptLocation: URL? = nil,
        joinScriptEnabled: Bool = false
    ) {
        self.taskExecutor = taskExecutor ?? NSUserAppleScriptTaskExecutor()
        self.messageCenter = messageCenter ?? SystemAppMessageCenter()
        self.applicationScriptsDirectory = applicationScriptsDirectory
            ?? FileManager.default.urls(for: .applicationScriptsDirectory, in: .userDomainMask).first
        self.joinScriptLocation = joinScriptLocation
        self.joinScriptEnabled = joinScriptEnabled
    }

    public func configureJoinScript(location: URL?, enabled: Bool) {
        joinScriptLocation = location
        joinScriptEnabled = enabled
    }

    public func run(eventStart event: EventModel) async throws {
        guard let applicationScriptsDirectory else {
            await report("The user Application Scripts directory is unavailable.")
            throw ScriptRunnerError.reported
        }
        let scriptURL = applicationScriptsDirectory.appendingPathComponent("eventStartScript.scpt")
        try await execute(scriptURL: scriptURL, event: event)
    }

    public func runJoinScript(ifConfigured event: EventModel) async throws {
        guard joinScriptEnabled else { return }
        guard let joinScriptLocation else {
            await report("No join-script directory is configured.")
            throw ScriptRunnerError.reported
        }
        let scriptURL = joinScriptLocation.appendingPathComponent("joinEventScript.scpt")
        try await execute(scriptURL: scriptURL, event: event)
    }

    private func execute(scriptURL: URL, event: EventModel) async throws {
        guard FileManager.default.isReadableFile(atPath: scriptURL.path) else {
            await report("Missing script: \(scriptURL.lastPathComponent)")
            throw ScriptRunnerError.reported
        }
        do {
            try await taskExecutor.execute(
                scriptURL: scriptURL,
                subroutine: "meetingStart",
                parameters: AppleScriptPayload(event: event).values
            )
        } catch {
            await report(error.localizedDescription)
            throw ScriptRunnerError.reported
        }
    }

    private func report(_ detail: String) async {
        await messageCenter.present(.scriptFailure(detail))
    }
}

@MainActor
public final class ScriptFileSaver {
    public enum SaveError: Error, Equatable, Sendable {
        case invalidDirectory(String)
        case invalidName(String)
        case missingApplicationScriptsDirectory
    }

    private let applicationScriptsDirectory: URL?

    public init(applicationScriptsDirectory: URL? = nil) {
        self.applicationScriptsDirectory = applicationScriptsDirectory
            ?? FileManager.default.urls(for: .applicationScriptsDirectory, in: .userDomainMask).first
    }

    public func save(source: String, named name: String, in directory: URL) async throws -> URL {
        guard name == "eventStartScript.scpt" || name == "joinEventScript.scpt" else {
            throw SaveError.invalidName(name)
        }
        guard let applicationScriptsDirectory else {
            throw SaveError.missingApplicationScriptsDirectory
        }
        let root = applicationScriptsDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let destinationDirectory = directory.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.path
        let destinationPath = destinationDirectory.path
        guard destinationPath == rootPath || destinationPath.hasPrefix(rootPath + "/") else {
            throw SaveError.invalidDirectory(directory.path)
        }
        try FileManager.default.createDirectory(
            at: destinationDirectory,
            withIntermediateDirectories: true
        )
        let destination = destinationDirectory.appendingPathComponent(name)
        try Data(source.utf8).write(to: destination, options: .atomic)
        return destination
    }

    public func saveScript(source: String, named name: String, in directory: URL) async throws -> URL {
        try await save(source: source, named: name, in: directory)
    }

    /// Settings are committed only after the atomic file write has succeeded.
    public func saveEventStartScript(source: String, store: any SettingsStore) async throws -> URL {
        guard let applicationScriptsDirectory else {
            throw SaveError.missingApplicationScriptsDirectory
        }
        let url = try await save(
            source: source,
            named: "eventStartScript.scpt",
            in: applicationScriptsDirectory
        )
        store.set(source, for: .eventStartScript)
        store.set(applicationScriptsDirectory, for: .eventStartScriptLocation)
        return url
    }

    public func saveJoinScript(source: String, store: any SettingsStore) async throws -> URL {
        guard let applicationScriptsDirectory else {
            throw SaveError.missingApplicationScriptsDirectory
        }
        let url = try await save(
            source: source,
            named: "joinEventScript.scpt",
            in: applicationScriptsDirectory
        )
        store.set(source, for: .joinEventScript)
        store.set(applicationScriptsDirectory, for: .joinEventScriptLocation)
        return url
    }
}
