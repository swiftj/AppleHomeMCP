import Foundation

/// What happened. Stored as text, so a kind added later needs no schema change.
struct EventKind: RawRepresentable, Hashable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// A characteristic changed value.
    static let characteristic = EventKind(rawValue: "characteristic")
    /// An accessory became reachable or unreachable; the values are booleans.
    static let reachability = EventKind(rawValue: "reachability")
    static let accessoryAdded = EventKind(rawValue: "accessory_added")
    static let accessoryRemoved = EventKind(rawValue: "accessory_removed")
    /// A scene ran; the scene's name is the new value.
    static let sceneRun = EventKind(rawValue: "scene_run")
    /// An automation fired; the automation's name is the new value.
    static let automationRun = EventKind(rawValue: "automation_run")
}

/// Who caused a change, as far as the recorder can tell.
enum EventSource: String {
    /// A write this server made.
    case own = "self"
    /// Anything else: the Home app, Siri, an automation, the device itself.
    case external
}

/// One row of the event log.
struct RecordedEvent: Equatable {
    /// The row id. Nil until the event has been stored.
    var id: Int64?
    /// Stored to the microsecond.
    var time: Date
    var kind: EventKind
    var home: String?
    var room: String?
    var accessoryID: String?
    var accessoryName: String?
    /// The service's catalogue name, such as `Lightbulb`.
    var service: String?
    /// The service's id, which tells apart two services of one type on one accessory.
    var serviceID: String?
    /// The characteristic's catalogue name, such as `Brightness`, or its UUID when
    /// the catalogue does not know it. See `RecordedEvent.characteristicName(_:)`.
    var characteristic: String?
    var oldValue: RecordedValue
    var newValue: RecordedValue
    var source: EventSource

    init(id: Int64? = nil, time: Date, kind: EventKind = .characteristic,
         home: String? = nil, room: String? = nil,
         accessoryID: String? = nil, accessoryName: String? = nil,
         service: String? = nil, serviceID: String? = nil, characteristic: String? = nil,
         oldValue: RecordedValue = .null, newValue: RecordedValue = .null,
         source: EventSource = .external) {
        self.id = id
        self.time = time
        self.kind = kind
        self.home = home
        self.room = room
        self.accessoryID = accessoryID
        self.accessoryName = accessoryName
        self.service = service
        self.serviceID = serviceID
        self.characteristic = characteristic.map(RecordedEvent.characteristicName)
        self.oldValue = oldValue
        self.newValue = newValue
        self.source = source
    }

    /// The name a characteristic is stored and queried under: its catalogue name when
    /// given as a name, alias or Apple-defined UUID ("On" and "25" both give `PowerState`),
    /// an upper-case UUID for a vendor characteristic, otherwise the text as given.
    static func characteristicName(_ nameOrUUID: String) -> String {
        let text = nameOrUUID.trimmingCharacters(in: .whitespacesAndNewlines)
        if let entry = HAPCatalogue.characteristic(named: text) ?? HAPCatalogue.characteristic(uuid: text) {
            return entry.name
        }
        return UUID(uuidString: text) != nil ? text.uppercased() : text
    }

    /// The event as JSON. Absent fields are null; an enumeration's value also gets its label.
    var dictionary: [String: Any] {
        var dict: [String: Any] = [
            "time": RecorderDate.string(time),
            "kind": kind.rawValue,
            "home": home ?? NSNull(),
            "room": room ?? NSNull(),
            "accessoryId": accessoryID ?? NSNull(),
            "accessoryName": accessoryName ?? NSNull(),
            "service": service ?? NSNull(),
            "serviceId": serviceID ?? NSNull(),
            "characteristic": characteristic ?? NSNull(),
            "oldValue": oldValue.json,
            "newValue": newValue.json,
            "source": source.rawValue
        ]
        if let id { dict["id"] = id }
        if let label = RecordedEvent.label(for: oldValue, characteristic: characteristic) { dict["oldLabel"] = label }
        if let label = RecordedEvent.label(for: newValue, characteristic: characteristic) { dict["newLabel"] = label }
        return dict
    }

    /// The catalogue label of an enumeration value, such as `closing` for CurrentDoorState 3.
    static func label(for value: RecordedValue, characteristic: String?) -> String? {
        guard case .integer(let raw) = value, let characteristic else { return nil }
        return HAPCatalogue.characteristic(named: characteristic)?.label(for: raw)
    }
}

/// Dates as the recorder stores and prints them.
enum RecorderDate {
    /// Whole microseconds since 1970, the form stored in the database.
    static func microseconds(_ date: Date) -> Int64 {
        let value = (date.timeIntervalSince1970 * 1_000_000).rounded()
        if value >= Double(Int64.max) { return .max }
        if value <= Double(Int64.min) { return .min }
        return Int64(value)
    }

    static func date(microseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(microseconds) / 1_000_000)
    }

    /// ISO 8601 in UTC with milliseconds, such as `2026-12-06T09:30:00.000Z`.
    static func string(_ date: Date) -> String {
        formatter.string(from: date)
    }

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
