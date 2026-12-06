import Foundation

/// One accessory in an ambiguity error, with enough detail to pick it next time.
struct DeviceCandidate: Equatable {
    let id: String
    let name: String
    let room: String?
    let home: String

    var dictionary: [String: Any] {
        var dict: [String: Any] = ["id": id, "name": name, "home": home]
        if let room { dict["room"] = room }
        return dict
    }
}

/// One service in an ambiguity or not-found error.
struct ServiceCandidate: Equatable {
    let id: String
    let name: String
    let typeUUID: String

    var dictionary: [String: Any] {
        ["id": id, "name": name, "typeUUID": typeUUID]
    }
}

/// Everything that can go wrong between tool arguments and a resolved service.
/// The tool layer turns `message` and `fields` into an MCP error result.
enum AddressingError: Error, Equatable {
    /// Neither `id` nor `name` was given.
    case missingDevice
    /// An argument was present but not a string.
    case notAString(field: String)
    /// No accessory (or service, for an id) matched. `query` is the name or id as given.
    case deviceNotFound(query: String)
    case homeNotFound(home: String, available: [String])
    case roomNotFound(room: String, available: [String])
    case ambiguousDevice(name: String, candidates: [DeviceCandidate])
    /// The accessory has no service of an acceptable type.
    case noControllableService
    /// The `service` argument matched nothing on the accessory.
    case serviceNotFound(query: String, available: [ServiceCandidate])
    case ambiguousService(accessory: String, candidates: [ServiceCandidate])

    var message: String {
        switch self {
        case .missingDevice:
            return "Missing device: give 'id' or 'name'"
        case .notAString(let field):
            return "'\(field)' must be a string"
        case .deviceNotFound(let query):
            return "Device not found: \(query)"
        case .homeNotFound(let home, _):
            return "Home not found: \(home)"
        case .roomNotFound(let room, _):
            return "Room not found: \(room)"
        case .ambiguousDevice(let name, let candidates):
            return "\(candidates.count) devices are named '\(name)'. Use 'id', or add 'room' or 'home'."
        case .noControllableService:
            return "No controllable service"
        case .serviceNotFound(let query, _):
            return "Service not found: \(query)"
        case .ambiguousService(let accessory, let candidates):
            return "'\(accessory)' has \(candidates.count) matching services. Give 'service' as a service id or name."
        }
    }

    /// Extra fields for the error result. Always JSON-serialisable; empty when there is nothing to add.
    var fields: [String: Any] {
        switch self {
        case .missingDevice, .notAString, .deviceNotFound, .noControllableService:
            return [:]
        case .homeNotFound(_, let available):
            return ["homes": available]
        case .roomNotFound(_, let available):
            return ["rooms": available]
        case .ambiguousDevice(_, let candidates):
            return ["candidates": candidates.map(\.dictionary)]
        case .serviceNotFound(_, let available):
            return ["services": available.map(\.dictionary)]
        case .ambiguousService(_, let candidates):
            return ["candidates": candidates.map(\.dictionary)]
        }
    }
}

extension AddressingError: LocalizedError {
    var errorDescription: String? { message }
}
