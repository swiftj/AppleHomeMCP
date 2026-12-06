import Foundation

// The slice of HomeKit's automation API (`HMTrigger`) the automation tools need, as
// protocols and values, in the same style as Core/Scenes/SceneModel.swift.

/// A characteristic an automation watches, with where it lives.
struct AutomationCharacteristic {
    let characteristic: CharacteristicModel
    let service: ServiceModel?
    let accessory: AccessoryModel?

    init(characteristic: CharacteristicModel, service: ServiceModel?, accessory: AccessoryModel?) {
        self.characteristic = characteristic
        self.service = service
        self.accessory = accessory
    }
}

enum SunEvent: String {
    case sunrise, sunset
}

/// One event that starts (or, as an end event, stops) an automation.
enum AutomationEvent {
    /// `HMCharacteristicEvent`: the characteristic takes `value`, or changes at all when nil.
    case characteristic(AutomationCharacteristic, value: Any?)
    /// `HMCharacteristicThresholdRangeEvent`: the value enters the range.
    case range(AutomationCharacteristic, minimum: Double?, maximum: Double?)
    /// `HMCalendarEvent`: a time of day.
    case time(hour: Int, minute: Int)
    /// `HMSignificantTimeEvent`: sunrise or sunset, `offsetMinutes` after it (negative: before).
    case sun(SunEvent, offsetMinutes: Int)
    /// `HMPresenceEvent`, as text: people arriving or leaving.
    case presence(String)
    /// `HMLocationEvent`, as text.
    case location(String)
    /// `HMDurationEvent`: an end event some seconds after the start.
    case duration(seconds: Double)
    /// Anything newer, by class name. Reported, never interpreted or dropped.
    case other(String)
}

enum AutomationKind {
    /// `HMTimerTrigger`: fires at `fireDate`, then every `recurrence` (as text) if there is one.
    case timer(fireDate: Date, recurrence: String?)
    /// `HMEventTrigger`. `conditions` is the predicate as text; `weekdays` are 1 (Sunday) to 7.
    case event(events: [AutomationEvent], endEvents: [AutomationEvent], conditions: String?, weekdays: [Int], once: Bool)
    case other(String)
}

/// Mirrors `HMTrigger`.
protocol AutomationModel {
    var id: String { get }
    var name: String { get }
    var isEnabled: Bool { get }
    /// `HMTrigger.lastFireDate`.
    var lastFired: Date? { get }
    var kind: AutomationKind { get }
    /// `HMTrigger.actionSets`: the scenes it runs, including one it owns itself.
    var scenes: [SceneModel] { get }
}

/// What starts a new automation: the three shapes the tools create.
enum AutomationTriggerSpec {
    case time(hour: Int, minute: Int)
    case sun(SunEvent, offsetMinutes: Int)
    case characteristic(CharacteristicModel, value: Any)
}

/// A validated request to create an automation.
struct AutomationSpec {
    let name: String
    let trigger: AutomationTriggerSpec
    /// 1 (Sunday) to 7; empty means every day.
    let weekdays: [Int]
    let scenes: [SceneModel]
    let enabled: Bool
}

/// An `HMHome` with its automations and the operations that change them.
protocol AutomationHomeModel: SceneHomeModel {
    /// `HMHome.triggers`.
    var automations: [AutomationModel] { get }
    /// `HMTrigger.enable(_:)`.
    func setEnabled(_ enabled: Bool, for automation: AutomationModel) async throws
    /// `HMHome.addTrigger(_:)`, `HMTrigger.addActionSet(_:)` for each scene, then `enable` when asked.
    func createAutomation(_ spec: AutomationSpec) async throws -> AutomationModel
    /// `HMHome.removeTrigger(_:)`.
    func deleteAutomation(_ automation: AutomationModel) async throws
}

struct ResolvedAutomation {
    let home: AutomationHomeModel
    let automation: AutomationModel
}

enum AutomationError: Error, LocalizedError {
    case missingAutomation
    case notFound(query: String, available: [String])
    case ambiguous(name: String, candidates: [[String: Any]])
    case homeNotFound(home: String, available: [String])
    case homeRequired(available: [String])
    case invalid(field: String, reason: String, fields: [String: Any] = [:])
    case nameTaken(name: String)
    case sceneNotFound(query: String, available: [String])

    var message: String {
        switch self {
        case .missingAutomation: return "Missing automation: give 'id' or 'name'"
        case .notFound(let query, _): return "Automation not found: \(query)"
        case .ambiguous(let name, let candidates): return "\(candidates.count) automations are named '\(name)'. Give 'id', or 'home' to pick one"
        case .homeNotFound(let home, _): return "Home not found: \(home)"
        case .homeRequired: return "There is more than one home and none is primary: give 'home'"
        case .invalid(let field, let reason, _): return "Invalid '\(field)': \(reason)"
        case .nameTaken(let name): return "An automation named '\(name)' already exists in this home"
        case .sceneNotFound(let query, _): return "Scene not found: \(query)"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .notFound(_, let available): return ["automations": available]
        case .ambiguous(_, let candidates): return ["candidates": candidates]
        case .homeNotFound(_, let available), .homeRequired(let available): return ["homes": available]
        case .invalid(let field, _, let fields): return fields.merging(["field": field]) { _, new in new }
        case .sceneNotFound(_, let available): return ["scenes": available]
        case .missingAutomation, .nameTaken: return [:]
        }
    }

    var errorDescription: String? { message }
}
