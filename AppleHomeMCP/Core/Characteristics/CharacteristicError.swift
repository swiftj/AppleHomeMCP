import Foundation

/// Why a characteristic could not be found, read or written. Like `AddressingError`,
/// each case gives a message and JSON-serialisable extra fields for the tool result.
enum CharacteristicError: Error, LocalizedError {
    case notFound(query: String, available: [String])
    case ambiguous(name: String, services: [ServiceCandidate])
    case notReadable(name: String)
    case notWritable(name: String)
    case unreachable(accessory: String)
    /// The write needs the safety gate (locks, garage doors, doors, alarms).
    case secure(name: String, service: String)
    case unsupportedFormat(name: String, format: String)
    case invalidValue(name: String, reason: String, fields: [String: Any])

    var message: String {
        switch self {
        case .notFound(let query, _):
            return "Characteristic not found: \(query)"
        case .ambiguous(let name, let services):
            return "\(services.count) services have a \(name) characteristic. Use 'service' to pick one"
        case .notReadable(let name):
            return "\(name) is not readable"
        case .notWritable(let name):
            return "\(name) is not writable"
        case .unreachable(let accessory):
            return "Device not reachable: \(accessory)"
        case .secure(let name, let service):
            return "\(name) on a \(service) service belongs to a lock, garage door, door or alarm. Use \(SecureControl.toolName) for these"
        case .unsupportedFormat(let name, let format):
            return "\(name) has format '\(format)', which cannot be written"
        case .invalidValue(let name, let reason, _):
            return "Invalid value for \(name): \(reason)"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .notFound(_, let available):
            return ["available": available]
        case .ambiguous(_, let services):
            return ["services": services.map(\.dictionary)]
        case .secure:
            return ["riskTier": RiskTier.secure.rawValue, "useTool": SecureControl.toolName]
        case .invalidValue(_, _, let fields):
            return fields
        case .notReadable, .notWritable, .unreachable, .unsupportedFormat:
            return [:]
        }
    }

    var errorDescription: String? { message }
}
