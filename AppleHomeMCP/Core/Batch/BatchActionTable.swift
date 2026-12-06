import Foundation

/// One named action and the characteristic writes it stands for.
struct BatchActionRule {
    enum Value {
        /// Always this value.
        case constant(Any)
        /// The action's `value` argument.
        case argument
        /// One entry of the action's `value` object, such as `hue` of a colour.
        case key(String)
        /// The action's `value` read as on or off and written as 1 or 0; on when absent.
        case flag
        /// The opposite of what the characteristic last reported.
        case toggle
    }

    struct Write {
        let characteristic: String
        let value: Value

        static func set(_ characteristic: String, _ value: Any) -> Write {
            Write(characteristic: characteristic, value: .constant(value))
        }

        static func argument(_ characteristic: String) -> Write {
            Write(characteristic: characteristic, value: .argument)
        }
    }

    let name: String
    /// Ways to carry the action out, in order of preference. The first alternative
    /// whose characteristics are all on the service is used, so a device type that
    /// spells the action differently adds an alternative rather than a new rule.
    let alternatives: [[Write]]

    var needsValue: Bool {
        alternatives.contains { $0.contains {
            switch $0.value {
            case .argument, .key: return true
            case .constant, .flag, .toggle: return false
            }
        } }
    }
}

/// The action-to-writes mapping shared by `control_device` and `control_devices`. Add a
/// row (or an alternative to a row) to teach both a new action; nothing else names a
/// characteristic.
enum BatchActionTable {
    static let rules: [BatchActionRule] = [
        // Power: lights, switches and outlets have PowerState; fans, valves, purifiers and TVs have Active.
        BatchActionRule(name: "on", alternatives: [[.set("PowerState", true)], [.set("Active", 1)]]),
        BatchActionRule(name: "off", alternatives: [[.set("PowerState", false)], [.set("Active", 0)]]),
        BatchActionRule(name: "toggle", alternatives: [[BatchActionRule.Write(characteristic: "PowerState", value: .toggle)],
                                                       [BatchActionRule.Write(characteristic: "Active", value: .toggle)]]),
        // Lights
        BatchActionRule(name: "brightness", alternatives: [[.argument("Brightness")]]),
        BatchActionRule(name: "color", alternatives: [[BatchActionRule.Write(characteristic: "Hue", value: .key("hue")),
                                                      BatchActionRule.Write(characteristic: "Saturation", value: .key("saturation"))]]),
        BatchActionRule(name: "color_temperature", alternatives: [[.argument("ColorTemperature")]]),
        // Locks
        BatchActionRule(name: "lock", alternatives: [[.set("LockTargetState", 1)]]),
        BatchActionRule(name: "unlock", alternatives: [[.set("LockTargetState", 0)]]),
        // Garage doors, then doors, windows and blinds
        BatchActionRule(name: "open", alternatives: [[.set("TargetDoorState", 0)], [.set("TargetPosition", 100)]]),
        BatchActionRule(name: "close", alternatives: [[.set("TargetDoorState", 1)], [.set("TargetPosition", 0)]]),
        BatchActionRule(name: "position", alternatives: [[.argument("TargetPosition")]]),
        BatchActionRule(name: "stop", alternatives: [[.set("HoldPosition", true)]]),
        BatchActionRule(name: "tilt", alternatives: [[.argument("TargetTiltAngle")], [.argument("TargetHorizontalTiltAngle")],
                                                     [.argument("TargetVerticalTiltAngle")]]),
        // Fans
        BatchActionRule(name: "speed", alternatives: [[.argument("RotationSpeed")]]),
        BatchActionRule(name: "direction", alternatives: [[.argument("RotationDirection")]]),
        BatchActionRule(name: "oscillate", alternatives: [[BatchActionRule.Write(characteristic: "SwingMode", value: .flag)]]),
        // Security systems
        BatchActionRule(name: "arm_home", alternatives: [[.set("SecuritySystemTargetState", 0)]]),
        BatchActionRule(name: "arm_away", alternatives: [[.set("SecuritySystemTargetState", 1)]]),
        BatchActionRule(name: "arm_night", alternatives: [[.set("SecuritySystemTargetState", 2)]]),
        BatchActionRule(name: "disarm", alternatives: [[.set("SecuritySystemTargetState", 3)]]),
        // Valves and sprinklers
        BatchActionRule(name: "duration", alternatives: [[.argument("SetDuration")]]),
        // Speakers
        BatchActionRule(name: "volume", alternatives: [[.argument("Volume")]]),
        BatchActionRule(name: "mute", alternatives: [[.set("Mute", true)]]),
        BatchActionRule(name: "unmute", alternatives: [[.set("Mute", false)]]),
    ]

    /// Other spellings of an action name, kept from the upstream tool.
    static let aliases: [String: String] = [
        "turn_on": "on", "turn_off": "off", "set_brightness": "brightness", "set_color": "color",
        "set_position": "position", "set_speed": "speed"
    ]

    static func rule(named name: String) -> BatchActionRule? {
        let wanted = aliases[name] ?? name
        return rules.first { $0.name == wanted }
    }

    /// Every action name accepted, the raw one included.
    static var actionNames: [String] {
        rules.map(\.name) + [BatchAction.rawName]
    }

    /// The named actions a service can carry out.
    static func available(on service: ServiceModel) -> [String] {
        rules.filter { rule in rule.alternatives.contains { $0.allSatisfy { has($0.characteristic, on: service) } } }.map(\.name)
    }

    /// Throws when the action is unknown or lacks an argument it needs.
    static func validate(_ action: BatchAction) throws {
        if action.name == BatchAction.rawName {
            guard let characteristic = action.characteristic, !characteristic.isEmpty else {
                throw BatchError.missingCharacteristic
            }
            guard action.value != nil else { throw BatchError.missingValue(action: action.name) }
            return
        }
        guard let rule = rule(named: action.name) else {
            throw BatchError.unknownAction(name: action.name, available: actionNames)
        }
        if rule.needsValue, action.value == nil {
            throw BatchError.missingValue(action: action.name)
        }
    }

    /// The writes `action` means on `service`, as characteristic and unvalidated value,
    /// or nil when the service has no way to carry the action out.
    static func writes(for action: BatchAction, on service: ServiceModel) throws -> [(characteristic: String, value: Any?)]? {
        try validate(action)
        if action.name == BatchAction.rawName, let characteristic = action.characteristic {
            return has(characteristic, on: service) ? [(characteristic, action.value)] : nil
        }
        guard let rule = rule(named: action.name),
              let chosen = rule.alternatives.first(where: { $0.allSatisfy { has($0.characteristic, on: service) } }) else {
            return nil
        }
        return try chosen.map { write in
            switch write.value {
            case .constant(let value):
                return (write.characteristic, value)
            case .argument:
                return (write.characteristic, action.value)
            case .key(let key):
                guard let value = (action.value as? [String: Any])?[key], !(value is NSNull) else {
                    throw BatchError.invalidValue(reason: "Action '\(action.name)' needs a 'value' object with '\(key)'")
                }
                return (write.characteristic, value)
            case .flag:
                return (write.characteristic, flag(action.value) ? 1 : 0)
            case .toggle:
                let current = characteristic(write.characteristic, on: service)?.value
                if let number = current as? NSNumber, !MCPJSON.isBoolean(number) {
                    return (write.characteristic, number.intValue == 0 ? 1 : 0)
                }
                return (write.characteristic, !((current as? NSNumber)?.boolValue ?? false))
            }
        }
    }

    /// On unless the value says otherwise: false, 0, "off", "false" and "no" are off.
    private static func flag(_ value: Any?) -> Bool {
        switch value {
        case let number as NSNumber: return number.doubleValue != 0
        case let text as String: return !["off", "false", "no", "0"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        default: return true
        }
    }

    private static func characteristic(_ name: String, on service: ServiceModel) -> CharacteristicModel? {
        let wanted = (HAPCatalogue.characteristic(named: name)?.uuid ?? HAPUUID.normalize(name)).uppercased()
        return service.characteristics.first { HAPUUID.normalize($0.typeUUID).uppercased() == wanted }
    }

    /// True when the service carries the characteristic, given by catalogue name or UUID.
    static func has(_ characteristic: String, on service: ServiceModel) -> Bool {
        let wanted = (HAPCatalogue.characteristic(named: characteristic)?.uuid ?? HAPUUID.normalize(characteristic)).uppercased()
        return service.characteristics.contains { HAPUUID.normalize($0.typeUUID).uppercased() == wanted }
    }
}
