import Foundation

/// Tells this server's own writes apart from everyone else's.
///
/// HomeKit does not say who caused a change. The server registers each write just
/// before making it; a change that then arrives for the same characteristic with the
/// same value inside the window is tagged `self`, and everything else `external`.
/// Each registered write accounts for one change. Thread-safe.
final class SelfWriteTracker {
    /// Seconds a registered write waits for its change. Bridged accessories can take a few seconds.
    static let defaultWindow: TimeInterval = 10

    private struct Entry {
        let accessoryID: String
        let serviceID: String?
        let characteristic: String
        let value: RecordedValue
        let time: Date
    }

    private let lock = NSLock()
    private let clock: () -> Date
    private let window: TimeInterval
    private var entries: [Entry] = []

    init(window: TimeInterval = SelfWriteTracker.defaultWindow, clock: @escaping () -> Date = Date.init) {
        self.window = max(0, window)
        self.clock = clock
    }

    /// Notes a write this server is about to make.
    /// - Parameter serviceID: Give it when known. A write registered without one matches a change on any service.
    func register(accessoryID: String, serviceID: String? = nil, characteristic: String, value: RecordedValue) {
        lock.withLock {
            let now = clock()
            expire(at: now)
            entries.append(Entry(accessoryID: accessoryID.lowercased(), serviceID: serviceID,
                                 characteristic: SelfWriteTracker.key(characteristic), value: value, time: now))
        }
    }

    /// Withdraws a registered write that failed, so a later external change to the same
    /// value is not mistaken for it.
    func cancel(accessoryID: String, serviceID: String? = nil, characteristic: String, value: RecordedValue) {
        lock.withLock {
            _ = take(accessoryID: accessoryID, serviceID: serviceID, characteristic: characteristic, value: value)
        }
    }

    /// The source of a change that has just arrived. A matching registered write is used up.
    func source(accessoryID: String, serviceID: String? = nil, characteristic: String, value: RecordedValue) -> EventSource {
        lock.withLock {
            expire(at: clock())
            return take(accessoryID: accessoryID, serviceID: serviceID, characteristic: characteristic, value: value)
                ? .own : .external
        }
    }

    /// Registered writes still waiting for their change.
    var pendingCount: Int {
        lock.withLock {
            expire(at: clock())
            return entries.count
        }
    }

    /// Removes the oldest matching entry. Call with the lock held.
    private func take(accessoryID: String, serviceID: String?, characteristic: String, value: RecordedValue) -> Bool {
        let accessory = accessoryID.lowercased()
        let name = SelfWriteTracker.key(characteristic)
        guard let index = entries.firstIndex(where: { entry in
            entry.accessoryID == accessory
                && entry.characteristic == name
                && (entry.serviceID == nil || serviceID == nil || entry.serviceID == serviceID)
                && entry.value.matches(value)
        }) else { return false }
        entries.remove(at: index)
        return true
    }

    /// Drops entries older than the window, and any dated in the future by a clock change.
    private func expire(at now: Date) {
        entries.removeAll { now.timeIntervalSince($0.time) > window || $0.time > now }
    }

    private static func key(_ characteristic: String) -> String {
        RecordedEvent.characteristicName(characteristic).lowercased()
    }
}
