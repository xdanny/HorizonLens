import Foundation

enum AsyncSupportError: Error, Sendable {
    case timeout
}

/// A continuation gate that lets a timeout return without waiting for an uncooperative task.
/// Actor isolation makes the completion gate atomic; the losing task is cancelled, and callers
/// must still generation-check any late side effects.
private actor TimeoutGate<T: Sendable> {
    private let continuation: CheckedContinuation<T, Error>
    private var finished = false
    private var workTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?

    init(continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func setWork(_ task: Task<Void, Never>) {
        if finished {
            task.cancel()
        } else {
            workTask = task
        }
    }

    func setTimer(_ task: Task<Void, Never>) {
        if finished {
            task.cancel()
        } else {
            timerTask = task
        }
    }

    func succeed(_ value: T) {
        guard let tasks = finishTasks() else { return }
        cancel(tasks)
        continuation.resume(returning: value)
    }

    func fail(_ error: Error) {
        guard let tasks = finishTasks() else { return }
        cancel(tasks)
        continuation.resume(throwing: error)
    }

    private func finishTasks() -> Tasks? {
        guard !finished else { return nil }
        finished = true
        return (workTask, timerTask)
    }

    private func cancel(_ tasks: Tasks) {
        tasks.0?.cancel()
        tasks.1?.cancel()
    }

    private typealias Tasks = (Task<Void, Never>?, Task<Void, Never>?)
}

func withTimeout<T: Sendable>(
    _ seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        let gate = TimeoutGate(continuation: continuation)
        let work = Task {
            do {
                let result = try await operation()
                await gate.succeed(result)
            } catch {
                await gate.fail(error)
            }
        }
        Task { await gate.setWork(work) }
        let timer = Task {
            do {
                let nanoseconds = UInt64(max(0, seconds) * 1_000_000_000)
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            work.cancel()
            await gate.fail(AsyncSupportError.timeout)
        }
        Task { await gate.setTimer(timer) }
    }
}

/// A small serial async queue used for OAuth Keychain mutations. Actor reentrancy is contained
/// by the explicit queue, so a delayed save cannot overtake a later sign-out delete.
actor SerialAsyncExecutor {
    private var operations: [@Sendable () async -> Void] = []
    private var running = false

    func perform<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            operations.append {
                do {
                    let result = try await operation()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            if !running {
                running = true
                Task { await self.drain() }
            }
        }
    }

    private func drain() async {
        while true {
            guard !operations.isEmpty else {
                running = false
                return
            }
            let operation = operations.removeFirst()
            await operation()
        }
    }
}
