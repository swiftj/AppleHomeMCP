import Foundation

/// Caps writes in a sliding window, one minute by default. Thread-safe.
///
/// A write made at time t counts until just before t + window: at exactly t + window
/// it no longer does.
final class WriteRateLimiter: @unchecked Sendable {
    let window: TimeInterval
    private let clock: () -> Date
    private let lock = NSLock()
    private var currentLimit: Int
    /// Times of the writes still inside the window, oldest first.
    private var stamps: [Date] = []

    /// - Parameters:
    ///   - limit: writes allowed per window; zero or less refuses every write.
    ///   - clock: the current time; replace it in tests.
    init(limit: Int, window: TimeInterval = 60, clock: @escaping () -> Date = { Date() }) {
        self.currentLimit = max(0, limit)
        self.window = window
        self.clock = clock
    }

    var limit: Int {
        lock.lock()
        defer { lock.unlock() }
        return currentLimit
    }

    /// Applies a new limit, for when the settings change. Writes already counted stay counted.
    func setLimit(_ limit: Int) {
        lock.lock()
        defer { lock.unlock() }
        currentLimit = max(0, limit)
    }

    /// Writes that could still be made right now.
    var remaining: Int {
        lock.lock()
        defer { lock.unlock() }
        prune(now: clock())
        return max(0, currentLimit - stamps.count)
    }

    /// Asks for room for `count` writes and records them if they all fit. A batch is
    /// allowed whole or refused whole. A count of zero or less is allowed and records nothing.
    func acquire(_ count: Int = 1) -> SafetyDecision {
        lock.lock()
        defer { lock.unlock() }
        guard count > 0 else { return .allow }
        let now = clock()
        prune(now: now)

        if stamps.count + count <= currentLimit {
            stamps.append(contentsOf: Array(repeating: now, count: count))
            return .allow
        }

        var fields: [String: Any] = [
            "writesPerMinute": currentLimit,
            "windowSeconds": window,
            "writesInWindow": stamps.count,
            "requested": count
        ]
        var advice = "The user can raise the limit."
        if count <= currentLimit {
            // Enough room opens once this many of the oldest writes have left the window.
            let mustExpire = stamps.count + count - currentLimit
            let wait = max(0, stamps[mustExpire - 1].addingTimeInterval(window).timeIntervalSince(now))
            let seconds = max(1, Int(wait.rounded(.up)))
            fields["retryAfterSeconds"] = seconds
            advice = "Try again in \(seconds) second\(seconds == 1 ? "" : "s"), or the user can raise the limit."
        } else if currentLimit > 0 {
            advice = "This call needs \(count) writes at once, more than the limit allows; split it up, or the user can raise the limit."
        }
        return SafetyPolicy.refuse(
            .rateLimited,
            "Refused: the limit of \(currentLimit) write\(currentLimit == 1 ? "" : "s") per \(Int(window)) seconds has been reached. \(advice)",
            fields
        )
    }

    private func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-window)
        if let firstKept = stamps.firstIndex(where: { $0 > cutoff }) {
            stamps.removeFirst(firstKept)
        } else {
            stamps.removeAll()
        }
    }
}
