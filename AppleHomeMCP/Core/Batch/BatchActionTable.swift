import Foundation

/// One named batch action and the characteristic writes it stands for.
struct BatchActionRule {
    enum Value {
        /// Always this value.
        case constant(Any)
        /// The action's `value` argument.
        case argument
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
    /// whose characteristics are all on the service is used, so a later device type
    /// that spells the action differently adds an alternative rather than a new rule.
    let alternatives: [[Write]]

    var needsValue: Bool {
        alternatives.contains { $0.contains { if case .argument = $0.value { return true } else { return false } } }
    }
}

/// The action-to-writes mapping for batch control. Add a row (or an alternative to a
/// row) to teach batches a new action; nothing else in the batch core names a
/// characteristic.
enum BatchActionTable {
    static let rules: [BatchActionRule] = [
        BatchActionRule(name: "on", alternatives: [[.set("PowerState", true)]]),
        BatchActionRule(name: "off", alternatives: [[.set("PowerState", false)]]),
        BatchActionRule(name: "brightness", alternatives: [[.argument("Brightness")]]),
    ]

    /// Every action name a batch accepts, the raw one included.
    static var actionNames: [String] {
        rules.map(\.name) + [BatchAction.rawName]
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
        guard let rule = rules.first(where: { $0.name == action.name }) else {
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
        guard let rule = rules.first(where: { $0.name == action.name }),
              let chosen = rule.alternatives.first(where: { $0.allSatisfy { has($0.characteristic, on: service) } }) else {
            return nil
        }
        return chosen.map { write in
            switch write.value {
            case .constant(let value): return (write.characteristic, value)
            case .argument: return (write.characteristic, action.value)
            }
        }
    }

    /// True when the service carries the characteristic, given by catalogue name or UUID.
    static func has(_ characteristic: String, on service: ServiceModel) -> Bool {
        let wanted = (HAPCatalogue.characteristic(named: characteristic)?.uuid ?? HAPUUID.normalize(characteristic)).uppercased()
        return service.characteristics.contains { HAPUUID.normalize($0.typeUUID).uppercased() == wanted }
    }
}
