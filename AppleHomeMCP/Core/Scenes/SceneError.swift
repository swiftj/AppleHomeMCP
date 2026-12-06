import Foundation

/// Why a scene could not be found, run or edited. Like `AddressingError` and
/// `CharacteristicError`, each case gives a message and JSON-serialisable extra
/// fields for the tool result.
enum SceneError: Error, LocalizedError {
    /// Neither `id` nor `name` was given.
    case missingScene
    case notAString(field: String)
    case sceneNotFound(query: String, available: [String])
    case ambiguousScene(name: String, candidates: [[String: Any]])
    case homeNotFound(home: String, available: [String])
    /// More than one home and none is primary, so `home` must be given.
    case homeRequired(available: [String])

    /// The scene writes to a lock, garage door, door or alarm. `actions` lists those writes.
    case secureScene(name: String, actions: [[String: Any]])
    /// An edit would put a Secure write into a scene. `action` is its index in the request.
    case secureAction(action: Int, characteristic: String, service: String, device: String)

    /// Deleting or renaming a scene that is not a user scene.
    case protectedScene(name: String, kind: SceneKind, operation: String)
    case invalidName(reason: String)
    case nameTaken(name: String)

    /// A requested action failed addressing or value validation; `message` and `fields`
    /// are the underlying error's.
    case invalidAction(list: String, action: Int, message: String, fields: [String: Any])
    /// Two requested actions name the same characteristic.
    case duplicateAction(list: String, action: Int, characteristic: String, device: String)
    /// A removal names a characteristic or action id the scene does not contain.
    case actionNotInScene(action: Int, query: String)
    /// A removal names an action that is not a characteristic write.
    case opaqueRemoval(action: Int, id: String)
    /// The same characteristic is in both `set` and `remove`.
    case conflictingEdit(characteristic: String, device: String)
    case nothingToChange

    /// HomeKit refused a step while a planned edit was being applied.
    case applyFailed(step: String, reason: String, fields: [String: Any])

    var message: String {
        switch self {
        case .missingScene:
            return "Missing scene: give 'id' or 'name'"
        case .notAString(let field):
            return "'\(field)' must be a string"
        case .sceneNotFound(let query, _):
            return "Scene not found: \(query)"
        case .ambiguousScene(let name, let candidates):
            return "\(candidates.count) scenes are named '\(name)'. Give 'id', or 'home' to pick one"
        case .homeNotFound(let home, _):
            return "Home not found: \(home)"
        case .homeRequired:
            return "There is more than one home. Give 'home'"
        case .secureScene(let name, let actions):
            return "'\(name)' is a Secure scene: \(actions.count) of its actions write to a lock, garage door, door or alarm. Secure scenes cannot be run here"
        case .secureAction(_, let characteristic, let service, let device):
            return "\(characteristic) on the \(service) service of '\(device)' is a Secure write (locks, garage doors, doors and alarms). It would make the scene Secure, and Secure scenes can neither be run nor built here"
        case .protectedScene(let name, let kind, let operation):
            if kind.isBuiltIn {
                return "'\(name)' is a built-in scene (\(kind.label)). Built-in scenes cannot be \(operation)"
            }
            if kind == .triggerOwned {
                return "'\(name)' belongs to an automation and cannot be \(operation) as a scene"
            }
            return "'\(name)' is not a user scene (\(kind.label)) and cannot be \(operation)"
        case .invalidName(let reason):
            return "Invalid scene name: \(reason)"
        case .nameTaken(let name):
            return "This home already has a scene named '\(name)'"
        case .invalidAction(let list, let action, let message, _):
            return "\(list)[\(action)]: \(message)"
        case .duplicateAction(let list, let action, let characteristic, let device):
            return "\(list)[\(action)]: \(characteristic) on '\(device)' is listed more than once"
        case .actionNotInScene(let action, let query):
            return "remove[\(action)]: the scene has no action for \(query)"
        case .opaqueRemoval(let action, _):
            return "remove[\(action)]: this action is not a characteristic write. It cannot be recreated here, so it is not removed; use the Home app"
        case .conflictingEdit(let characteristic, let device):
            return "\(characteristic) on '\(device)' is in both 'set' and 'remove'"
        case .nothingToChange:
            return "Nothing to change: give a new name, actions to set or actions to remove"
        case .applyFailed(let step, let reason, _):
            return "HomeKit refused to \(step): \(reason)"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .missingScene, .notAString, .invalidName, .nameTaken, .nothingToChange, .conflictingEdit:
            return [:]
        case .sceneNotFound(_, let available):
            return ["scenes": available]
        case .ambiguousScene(_, let candidates):
            return ["candidates": candidates]
        case .homeNotFound(_, let available), .homeRequired(let available):
            return ["homes": available]
        case .secureScene(_, let actions):
            return ["riskTier": RiskTier.secure.rawValue, "secureActions": actions]
        case .secureAction(let action, _, _, _):
            return ["riskTier": RiskTier.secure.rawValue, "action": action]
        case .protectedScene(_, let kind, _):
            return ["type": kind.label, "builtIn": kind.isBuiltIn]
        case .invalidAction(_, let action, _, let fields):
            return fields.merging(["action": action]) { _, index in index }
        case .duplicateAction(_, let action, _, _), .actionNotInScene(let action, _):
            return ["action": action]
        case .opaqueRemoval(let action, let id):
            return ["action": action, "actionId": id]
        case .applyFailed(_, _, let fields):
            return fields
        }
    }

    var errorDescription: String? { message }
}
