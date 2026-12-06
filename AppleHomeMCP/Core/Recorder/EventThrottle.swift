import Foundation

/// Keeps chatty characteristics from flooding the event log.
///
/// A characteristic with an interval is recorded at most once per interval for each
/// accessory and service; changes arriving sooner are dropped. A characteristic with
/// no interval, which is every state such as power, motion or a lock, always passes.
/// Thread-safe.
final class EventThrottle {
    /// Seconds between recorded changes for the measurements that report continuously:
    /// the environmental sensors in the catalogue and Eve's vendor-specific energy readings.
    static let defaultIntervals: [String: TimeInterval] = {
        let names = [
            "CurrentTemperature", "CurrentRelativeHumidity", "CurrentAmbientLightLevel",
            "CarbonMonoxideLevel", "CarbonDioxideLevel", "OzoneDensity", "NitrogenDioxideDensity",
            "SulphurDioxideDensity", "PM2_5Density", "PM10Density", "VOCDensity",
            "E863F10A-079E-48FF-8F27-9C2605A29F52", // Eve: voltage
            "E863F10C-079E-48FF-8F27-9C2605A29F52", // Eve: total consumption
            "E863F10D-079E-48FF-8F27-9C2605A29F52", // Eve: consumption (power draw)
            "E863F126-079E-48FF-8F27-9C2605A29F52"  // Eve: electric current
        ]
        return Dictionary(uniqueKeysWithValues: names.map { ($0, 60) })
    }()

    private struct Key: Hashable {
        let accessoryID: String
        let serviceID: String
        let characteristic: String
    }

    private let lock = NSLock()
    private let clock: () -> Date
    private var intervals: [String: TimeInterval] = [:]
    private var fallback: TimeInterval
    private var lastRecorded: [Key: Date] = [:]

    /// - Parameters:
    ///   - intervals: Minimum seconds between recorded changes, by characteristic name, alias or UUID.
    ///   - defaultInterval: The interval for every other characteristic. Zero, the default, lets them all pass.
    ///   - clock: The current time, injectable for tests.
    init(intervals: [String: TimeInterval] = EventThrottle.defaultIntervals, defaultInterval: TimeInterval = 0,
         clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        self.fallback = max(0, defaultInterval)
        for (name, interval) in intervals {
            self.intervals[EventThrottle.key(name)] = max(0, interval)
        }
    }

    /// The interval applied to a characteristic, in seconds. Zero means unthrottled.
    func interval(for characteristic: String) -> TimeInterval {
        lock.withLock { intervals[EventThrottle.key(characteristic)] ?? fallback }
    }

    /// Sets a characteristic's interval. Zero lets every change pass; nil returns it to the default interval.
    func setInterval(_ interval: TimeInterval?, for characteristic: String) {
        lock.withLock { intervals[EventThrottle.key(characteristic)] = interval.map { max(0, $0) } }
    }

    /// The interval for characteristics that have none of their own.
    var defaultInterval: TimeInterval {
        get { lock.withLock { fallback } }
        set { lock.withLock { fallback = max(0, newValue) } }
    }

    /// True when this change should be recorded. A true answer starts the characteristic's
    /// interval, so ask once per change and record when told to.
    func shouldRecord(accessoryID: String, serviceID: String? = nil, characteristic: String) -> Bool {
        let name = EventThrottle.key(characteristic)
        return lock.withLock {
            let interval = intervals[name] ?? fallback
            guard interval > 0 else { return true }
            let key = Key(accessoryID: accessoryID.lowercased(), serviceID: serviceID ?? "", characteristic: name)
            let now = clock()
            // A clock that went backwards must not silence the characteristic until it catches up.
            if let last = lastRecorded[key], now >= last, now.timeIntervalSince(last) < interval {
                return false
            }
            lastRecorded[key] = now
            return true
        }
    }

    /// Forgets what was recorded when, so the next change of everything passes.
    /// With an accessory id, only for that accessory (when it is removed, say).
    func reset(accessoryID: String? = nil) {
        lock.withLock {
            if let accessoryID {
                let wanted = accessoryID.lowercased()
                lastRecorded = lastRecorded.filter { $0.key.accessoryID != wanted }
            } else {
                lastRecorded.removeAll()
            }
        }
    }

    private static func key(_ characteristic: String) -> String {
        RecordedEvent.characteristicName(characteristic).lowercased()
    }
}
