import Foundation

/// Why a batch call was refused as a whole. Like `AddressingError`, each case gives a
/// message and JSON-serialisable extra fields for the tool result. Problems with a
/// single device do not throw; they are reported in that device's entry.
enum BatchError: Error, LocalizedError {
    case invalidSelection(reason: String)
    case missingAction
    case unknownAction(name: String, available: [String])
    case missingValue(action: String)
    /// The raw action was given without a characteristic.
    case missingCharacteristic
    case unknownType(type: String, available: [String])
    /// A filter named a zone but no zone lookup is wired in.
    case zonesNotSupported
    case zoneNotFound(zone: String)
    /// A filter matched more devices than the limit and the call was not a dry run.
    case overLimit(count: Int, limit: Int)
    /// A plan made as a dry run was handed to the executor.
    case dryRunPlan

    var message: String {
        switch self {
        case .invalidSelection(let reason):
            return "Invalid selection: \(reason)"
        case .missingAction:
            return "Missing 'action'"
        case .unknownAction(let name, _):
            return "Unknown action: \(name)"
        case .missingValue(let action):
            return "Action '\(action)' needs a 'value'"
        case .missingCharacteristic:
            return "Action '\(BatchAction.rawName)' needs a 'characteristic'"
        case .unknownType(let type, _):
            return "Unknown device type: \(type)"
        case .zonesNotSupported:
            return "Filtering by zone is not supported yet. Filter by room or home instead"
        case .zoneNotFound(let zone):
            return "Zone not found: \(zone)"
        case .overLimit(let count, let limit):
            return "The filter matches \(count) devices, more than the limit of \(limit). Run it with dry_run first, or narrow the filter"
        case .dryRunPlan:
            return "A dry-run plan cannot be executed. Plan again without dry_run"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .unknownAction(_, let available):
            return ["actions": available]
        case .unknownType(_, let available):
            return ["types": available]
        case .overLimit(let count, let limit):
            return ["count": count, "limit": limit, "dryRunRequired": true]
        case .invalidSelection, .missingAction, .missingValue, .missingCharacteristic,
             .zonesNotSupported, .zoneNotFound, .dryRunPlan:
            return [:]
        }
    }

    var errorDescription: String? { message }

    /// The message and extra fields of any error this core can meet, for a per-device entry.
    static func describe(_ error: Error) -> (message: String, fields: [String: Any]) {
        switch error {
        case let error as BatchError:
            return (error.message, error.fields)
        case let error as AddressingError:
            return (error.message, error.fields)
        case let error as CharacteristicError:
            return (error.message, error.fields)
        default:
            return (error.localizedDescription, [:])
        }
    }
}
