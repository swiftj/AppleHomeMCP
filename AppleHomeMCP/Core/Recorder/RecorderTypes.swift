import Foundation

/// Which events `EventStore.events(filter:)` returns. Every field narrows the result;
/// text fields match without regard to case.
struct EventFilter: Equatable {
    static let defaultLimit = 100
    static let maximumLimit = 1000

    var deviceID: String?
    var home: String?
    var room: String?
    var kind: EventKind?
    /// A service's catalogue name, such as `MotionSensor`.
    var service: String?
    /// A characteristic's name, alias or UUID.
    var characteristic: String?
    var source: EventSource?
    /// Events at or after this time.
    var from: Date?
    /// Events before this time.
    var to: Date?
    /// Clamped to 1...`maximumLimit`.
    var limit: Int = EventFilter.defaultLimit
    /// `EventPage.nextCursor` of the previous page, with the other fields unchanged.
    var cursor: String?

    init(deviceID: String? = nil, home: String? = nil, room: String? = nil, kind: EventKind? = nil,
         service: String? = nil, characteristic: String? = nil, source: EventSource? = nil,
         from: Date? = nil, to: Date? = nil, limit: Int = EventFilter.defaultLimit, cursor: String? = nil) {
        self.deviceID = deviceID
        self.home = home
        self.room = room
        self.kind = kind
        self.service = service
        self.characteristic = characteristic
        self.source = source
        self.from = from
        self.to = to
        self.limit = limit
        self.cursor = cursor
    }
}

/// One page of events, newest first.
struct EventPage: Equatable {
    let events: [RecordedEvent]
    /// Pass as `EventFilter.cursor` for the next older page. Nil on the last page.
    let nextCursor: String?

    var dictionary: [String: Any] {
        [
            "events": events.map(\.dictionary),
            "count": events.count,
            "nextCursor": nextCursor ?? NSNull()
        ]
    }
}

/// One value a characteristic took.
struct HistoryPoint: Equatable {
    let time: Date
    let value: RecordedValue
    let source: EventSource
}

/// One characteristic's changes over a period.
struct CharacteristicHistory: Equatable {
    let service: String?
    let serviceID: String?
    let characteristic: String
    /// Oldest first. Holds the newest points only when `truncated`.
    let points: [HistoryPoint]
    /// Every change in the period, including any left out of `points`.
    let count: Int
    /// Over every numeric value in the period. Nil when none was numeric.
    let minimum: Double?
    let maximum: Double?
    /// The newest value in the period.
    let last: RecordedValue
    let lastTime: Date
    let truncated: Bool

    var dictionary: [String: Any] {
        var dict: [String: Any] = [
            "service": service ?? NSNull(),
            "serviceId": serviceID ?? NSNull(),
            "characteristic": characteristic,
            "count": count,
            "last": last.json,
            "lastTime": RecorderDate.string(lastTime),
            "truncated": truncated,
            "values": points.map { point -> [String: Any] in
                var item: [String: Any] = [
                    "time": RecorderDate.string(point.time),
                    "value": point.value.json,
                    "source": point.source.rawValue
                ]
                if let label = RecordedEvent.label(for: point.value, characteristic: characteristic) {
                    item["label"] = label
                }
                return item
            }
        ]
        if let label = RecordedEvent.label(for: last, characteristic: characteristic) { dict["lastLabel"] = label }
        if let minimum, let maximum {
            dict["minimum"] = minimum
            dict["maximum"] = maximum
        }
        return dict
    }
}

/// One device's characteristic changes over a period.
struct DeviceHistory: Equatable {
    let deviceID: String
    /// The accessory's name on its newest event in the period.
    let accessoryName: String?
    let from: Date
    let to: Date
    /// Sorted by service, service id, then characteristic.
    let characteristics: [CharacteristicHistory]

    var dictionary: [String: Any] {
        [
            "deviceId": deviceID,
            "name": accessoryName ?? NSNull(),
            "from": RecorderDate.string(from),
            "to": RecorderDate.string(to),
            "characteristics": characteristics.map(\.dictionary)
        ]
    }
}

/// A period with no recorder session, so nothing that happened in it was captured.
struct CoverageGap: Equatable {
    let from: Date
    let to: Date

    var duration: TimeInterval { to.timeIntervalSince(from) }

    var dictionary: [String: Any] {
        [
            "from": RecorderDate.string(from),
            "to": RecorderDate.string(to),
            "seconds": (duration * 1000).rounded() / 1000
        ]
    }
}

/// What `get_recorder_status` reports, apart from gaps.
struct RecorderStatus: Equatable {
    /// True while this store has a session open.
    let isRunning: Bool
    let runningSince: Date?
    let lastHeartbeat: Date?
    let eventCount: Int
    let oldestEvent: Date?
    let newestEvent: Date?
    /// Start of the earliest session on record: there is no coverage before it.
    let coverageFrom: Date?
    let databaseSizeBytes: Int64
    let retention: TimeInterval
    /// Nil for an in-memory database.
    let path: String?
    let schemaVersion: Int

    var dictionary: [String: Any] {
        [
            "running": isRunning,
            "runningSince": runningSince.map(RecorderDate.string) ?? NSNull(),
            "lastHeartbeat": lastHeartbeat.map(RecorderDate.string) ?? NSNull(),
            "eventCount": eventCount,
            "oldestEvent": oldestEvent.map(RecorderDate.string) ?? NSNull(),
            "newestEvent": newestEvent.map(RecorderDate.string) ?? NSNull(),
            "coverageFrom": coverageFrom.map(RecorderDate.string) ?? NSNull(),
            "databaseSizeBytes": databaseSizeBytes,
            "retentionDays": (retention / 86_400 * 100).rounded() / 100,
            "path": path ?? NSNull(),
            "schemaVersion": schemaVersion
        ]
    }
}
