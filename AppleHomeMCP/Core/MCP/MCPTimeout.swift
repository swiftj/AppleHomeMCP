import Foundation

/// Runs an async operation with a deadline.
///
/// The operation and the timer run as two tasks and whichever finishes first decides
/// the outcome. On timeout the operation's task is cancelled but not awaited, so a
/// handler that ignores cancellation (a HomeKit callback that never fires, say)
/// cannot hold up the caller. A task group would wait for it.
enum MCPTimeout {
    /// Thrown by `run` when the deadline passes first.
    struct TimedOut: Error {}

    typealias Outcome = Result<[String: Any], Error>

    static func run(
        seconds: TimeInterval,
        operation: @escaping () async throws -> [String: Any]
    ) async throws -> [String: Any] {
        let outcome: Outcome = await withCheckedContinuation { continuation in
            let race = Race(continuation)
            let work = Task {
                do {
                    race.finish(.success(try await operation()))
                } catch {
                    race.finish(.failure(error))
                }
            }
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                if race.finish(.failure(TimedOut())) {
                    work.cancel()
                }
            }
            race.onFinish { timer.cancel() }
        }
        return try outcome.get()
    }

    /// "15" for 15.0, "0.5" for 0.5.
    static func describe(_ seconds: TimeInterval) -> String {
        seconds == seconds.rounded() && abs(seconds) < 1e9 ? String(Int(seconds)) : String(seconds)
    }

    /// Resumes the continuation exactly once, with whichever outcome arrives first.
    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var finished = false
        private var cleanup: (() -> Void)?

        init(_ continuation: CheckedContinuation<Outcome, Never>) {
            self.continuation = continuation
        }

        /// Returns true if this call decided the outcome.
        @discardableResult
        func finish(_ outcome: Outcome) -> Bool {
            let (pending, cleanup) = claim()
            cleanup?()
            pending?.resume(returning: outcome)
            return pending != nil
        }

        /// Runs `action` once the race is decided, or at once if it already is.
        func onFinish(_ action: @escaping () -> Void) {
            if !store(action) { action() }
        }

        private func claim() -> (CheckedContinuation<Outcome, Never>?, (() -> Void)?) {
            lock.lock()
            defer { lock.unlock() }
            let result = (continuation, cleanup)
            continuation = nil
            cleanup = nil
            finished = true
            return result
        }

        private func store(_ action: @escaping () -> Void) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finished { return false }
            cleanup = action
            return true
        }
    }
}
