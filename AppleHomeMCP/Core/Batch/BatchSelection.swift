import Foundation

/// Which devices a filter selects. Every field narrows the match; an empty filter
/// matches every user-facing service in every home.
struct BatchFilter: Equatable {
    var room: String?
    /// A home name or id.
    var home: String?
    /// A catalogue device type (`light`, `outlet`, `fan`) or service name (`Lightbulb`).
    var type: String?
    /// Hook for zones. The model protocols do not describe zones yet, so a filter with a
    /// zone only resolves when the caller hands `BatchResolver` a `ZoneLookup`; without
    /// one it is refused with `BatchError.zonesNotSupported`.
    var zone: String?

    init(room: String? = nil, home: String? = nil, type: String? = nil, zone: String? = nil) {
        self.room = room
        self.home = home
        self.type = type
        self.zone = zone
    }
}

/// One device with the action to apply to it, for a batch of different actions.
struct BatchPair {
    let device: DeviceSelector
    let action: BatchAction
}

/// What a batch call is about.
///
/// There is deliberately no case, field or flag here that admits Secure devices
/// (locks, garage doors, doors, security systems) to a batch write.
enum BatchSelection {
    /// Explicitly listed devices, by id or by name.
    case devices([DeviceSelector])
    case filter(BatchFilter)
    /// A list of device and action pairs.
    case pairs([BatchPair])

    /// Reads exactly one of:
    ///
    ///     {"ids": ["<uuid>", ...]}  and/or  {"devices": [{"name": "Lamp", "room": "Office"}, ...]}
    ///     {"filter": {"room": "Office", "home": "Home", "type": "light"}}
    ///     {"actions": [{"id": "<uuid>", "action": "brightness", "value": 40}, ...]}
    init(arguments: [String: Any]) throws {
        let ids = Self.present(arguments["ids"])
        let devices = Self.present(arguments["devices"])
        let filter = Self.present(arguments["filter"])
        let actions = Self.present(arguments["actions"])

        let given = [ids ?? devices, filter, actions].compactMap { $0 }.count
        guard given == 1 else {
            throw BatchError.invalidSelection(
                reason: given == 0 ? "give one of 'ids', 'devices', 'filter' or 'actions'"
                                   : "give only one of 'ids'/'devices', 'filter' and 'actions'")
        }

        if let filter {
            guard let dict = filter as? [String: Any] else {
                throw BatchError.invalidSelection(reason: "'filter' must be an object")
            }
            self = .filter(BatchFilter(room: try Self.string("room", in: dict), home: try Self.string("home", in: dict),
                                       type: try Self.string("type", in: dict), zone: try Self.string("zone", in: dict)))
            return
        }

        if let actions {
            guard let items = actions as? [[String: Any]], !items.isEmpty else {
                throw BatchError.invalidSelection(reason: "'actions' must be a non-empty list of objects")
            }
            self = .pairs(try items.map { BatchPair(device: try DeviceSelector(arguments: $0), action: try BatchAction(arguments: $0)) })
            return
        }

        var selectors: [DeviceSelector] = []
        if let ids {
            guard let list = ids as? [String] else {
                throw BatchError.invalidSelection(reason: "'ids' must be a list of strings")
            }
            selectors += list.map { DeviceSelector(target: .id($0.trimmingCharacters(in: .whitespacesAndNewlines))) }
        }
        if let devices {
            guard let list = devices as? [[String: Any]] else {
                throw BatchError.invalidSelection(reason: "'devices' must be a list of objects")
            }
            selectors += try list.map { try DeviceSelector(arguments: $0) }
        }
        guard !selectors.isEmpty else {
            throw BatchError.invalidSelection(reason: "the device list is empty")
        }
        self = .devices(selectors)
    }

    private static func present(_ value: Any?) -> Any? {
        guard let value, !(value is NSNull) else { return nil }
        return value
    }

    private static func string(_ field: String, in dict: [String: Any]) throws -> String? {
        guard let raw = present(dict[field]) else { return nil }
        guard let string = raw as? String else {
            throw BatchError.invalidSelection(reason: "'\(field)' must be a string")
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// What to do to each selected device: a named action from `BatchActionTable`, or a
/// raw characteristic and value.
struct BatchAction {
    /// The action name that means "write `characteristic` = `value`".
    static let rawName = "characteristic"

    /// Lower-case action name: `on`, `off`, `brightness`, `characteristic`.
    let name: String
    let value: Any?
    /// Only for the raw action: a characteristic name or UUID.
    let characteristic: String?

    init(name: String, value: Any? = nil, characteristic: String? = nil) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.value = value
        self.characteristic = characteristic
    }

    static let on = BatchAction(name: "on")
    static let off = BatchAction(name: "off")

    static func brightness(_ value: Any) -> BatchAction {
        BatchAction(name: "brightness", value: value)
    }

    static func characteristic(_ characteristic: String, value: Any?) -> BatchAction {
        BatchAction(name: rawName, value: value, characteristic: characteristic)
    }

    /// Reads `action`, `value` and `characteristic`. A `characteristic` with no
    /// `action` is the raw action.
    init(arguments: [String: Any]) throws {
        let characteristic = (arguments["characteristic"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = arguments["value"]
        if value is NSNull { value = nil }

        if let name = arguments["action"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.init(name: name, value: value, characteristic: characteristic)
        } else if let characteristic, !characteristic.isEmpty {
            self.init(name: Self.rawName, value: value, characteristic: characteristic)
        } else {
            throw BatchError.missingAction
        }
    }
}
