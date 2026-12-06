import Foundation

// The slice of HomeKit that renaming and reorganising needs (`HMRoom`, `HMZone`,
// `HMServiceGroup` and the `HMHome` calls that change them), as protocols, in the
// same style as Core/Scenes/SceneModel.swift.

/// Mirrors `HMZone`: a named set of rooms.
protocol ZoneModel {
    var id: String { get }
    var name: String { get }
    var rooms: [RoomModel] { get }
}

/// Mirrors `HMServiceGroup`: services controlled as one.
protocol ServiceGroupModel {
    var id: String { get }
    var name: String { get }
    var services: [ServiceModel] { get }
}

/// An `HMHome` with its zones and groups and the operations that reorganise it.
protocol HousekeepingHomeModel: HomeModel {
    /// `HMHome.roomForEntireHome`: where accessories without a room live.
    var defaultRoom: RoomModel { get }
    var zones: [ZoneModel] { get }
    var groups: [ServiceGroupModel] { get }

    func rename(accessory: AccessoryModel, to name: String) async throws
    func rename(service: ServiceModel, to name: String) async throws
    func move(_ accessory: AccessoryModel, to room: RoomModel) async throws

    func addRoom(named name: String) async throws -> RoomModel
    func rename(room: RoomModel, to name: String) async throws
    func remove(room: RoomModel) async throws

    func addZone(named name: String) async throws -> ZoneModel
    func rename(zone: ZoneModel, to name: String) async throws
    func remove(zone: ZoneModel) async throws
    func add(room: RoomModel, to zone: ZoneModel) async throws
    func remove(room: RoomModel, from zone: ZoneModel) async throws

    func addGroup(named name: String) async throws -> ServiceGroupModel
    func rename(group: ServiceGroupModel, to name: String) async throws
    func remove(group: ServiceGroupModel) async throws
    func add(service: ServiceModel, to group: ServiceGroupModel) async throws
    func remove(service: ServiceModel, from group: ServiceGroupModel) async throws
}

/// A validated change, ready to preview or apply.
struct HousekeepingPlan {
    /// What is being changed, for the change log.
    let subject: String
    /// The change in words, with old and new values, enough to reverse it by hand.
    let detail: String
    /// What a dry run returns.
    let preview: [String: Any]
    let apply: @MainActor () async throws -> [String: Any]
}

enum HousekeepingError: Error, LocalizedError {
    case invalid(field: String, reason: String)
    case unknownAction(action: String?, available: [String])
    /// `kind` is "room", "zone" or "group".
    case missing(kind: String)
    case notFound(kind: String, query: String, available: [String])
    case ambiguous(kind: String, name: String, candidates: [[String: Any]])
    case nameTaken(kind: String, name: String)
    case homeNotFound(home: String, available: [String])
    case homeRequired(available: [String])

    var message: String {
        switch self {
        case .invalid(let field, let reason): return "Invalid '\(field)': \(reason)"
        case .unknownAction(let action, let available):
            return action.map { "Unknown action '\($0)'" } ?? "Missing 'action': give one of \(available.joined(separator: ", "))"
        case .missing(let kind): return "Missing \(kind): give 'id' or 'name'"
        case .notFound(let kind, let query, _): return "\(kind.capitalized) not found: \(query)"
        case .ambiguous(let kind, let name, let candidates):
            return "\(candidates.count) \(kind)s are named '\(name)'. Give 'id', or 'home' to pick one"
        case .nameTaken(let kind, let name): return "A \(kind) named '\(name)' already exists in this home"
        case .homeNotFound(let home, _): return "Home not found: \(home)"
        case .homeRequired: return "There is more than one home and none is primary: give 'home'"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .invalid(let field, _): return ["field": field]
        case .unknownAction(_, let available): return ["actions": available]
        case .notFound(let kind, _, let available): return ["\(kind)s": available]
        case .ambiguous(_, _, let candidates): return ["candidates": candidates]
        case .homeNotFound(_, let available), .homeRequired(let available): return ["homes": available]
        case .missing, .nameTaken: return [:]
        }
    }

    var errorDescription: String? { message }
}
