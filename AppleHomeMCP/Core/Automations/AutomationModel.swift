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

/// `HMPresenceEventType`: which arrivals or departures start an automation.
enum PresenceEventKind: String, CaseIterable {
    case arrives, leaves
    case firstArrives = "first_arrives"
    case lastLeaves = "last_leaves"
}

/// `HMPresenceEventUserType`: whose presence counts.
enum PresenceWho: String, CaseIterable {
    case anyone, me

    var text: String { self == .me ? "this user" : "anyone in the home" }
}

extension PresenceEventKind {
    func text(_ who: PresenceWho) -> String {
        switch self {
        case .arrives: return "\(who.text) arrives home"
        case .leaves: return "\(who.text) leaves home"
        case .firstArrives: return "the first person arrives home (\(who.text))"
        case .lastLeaves: return "the last person leaves home (\(who.text))"
        }
    }
}

/// What starts a new automation: the shapes the tools create.
enum AutomationTriggerSpec {
    case time(hour: Int, minute: Int)
    case sun(SunEvent, offsetMinutes: Int)
    case characteristic(CharacteristicModel, value: Any)
    case presence(PresenceEventKind, who: PresenceWho)
}

/// How a device value is compared in a condition.
enum ValueComparison: String, CaseIterable {
    case equals, notEquals = "not_equals"
    case lessThan = "less_than", lessOrEqual = "less_or_equal"
    case greaterThan = "greater_than", greaterOrEqual = "greater_or_equal"

    var isOrdered: Bool { self != .equals && self != .notEquals }

    var symbol: String {
        switch self {
        case .equals: return "is"
        case .notEquals: return "is not"
        case .lessThan: return "is below"
        case .lessOrEqual: return "is at most"
        case .greaterThan: return "is above"
        case .greaterOrEqual: return "is at least"
        }
    }

    init?(argument: String) {
        let aliases: [String: ValueComparison] = ["==": .equals, "=": .equals, "!=": .notEquals, "<": .lessThan, "<=": .lessOrEqual,
                                                  ">": .greaterThan, ">=": .greaterOrEqual]
        let key = argument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let found = aliases[key] ?? ValueComparison(rawValue: key) else { return nil }
        self = found
    }
}

/// A condition on a device's value at the moment the automation would start:
/// `HMEventTrigger.predicateForEvaluatingTrigger(_:relatedBy:toValue:)`.
struct AutomationValueCondition {
    let characteristic: CharacteristicModel
    let comparison: ValueComparison
    let value: Any
    /// "Front Door LockCurrentState is secured", worked out when the condition was parsed.
    let text: String
}

/// One end of a time-of-day condition.
enum AutomationTimePoint: Equatable {
    case sun(SunEvent)
    case time(hour: Int, minute: Int)

    var text: String {
        switch self {
        case .sun(let sun): return sun.rawValue
        case .time(let hour, let minute): return String(format: "%02d:%02d", hour, minute)
        }
    }

    /// Minutes into the day, taking sunrise as 06:00 and sunset as 18:00. Only used to
    /// tell whether a window runs past midnight.
    var approximateMinutes: Int {
        switch self {
        case .sun(.sunrise): return 360
        case .sun(.sunset): return 1080
        case .time(let hour, let minute): return hour * 60 + minute
        }
    }
}

/// When an automation is allowed to run: after a point, before a point, or between two.
/// A window whose start is later in the day than its end (sunset to sunrise, 22:00 to
/// 06:00) runs past midnight.
struct AutomationCondition: Equatable {
    let after: AutomationTimePoint?
    let before: AutomationTimePoint?
    /// Device values that must also hold. All of them, and the time window, must be true.
    let values: [AutomationValueCondition]

    init(after: AutomationTimePoint? = nil, before: AutomationTimePoint? = nil, values: [AutomationValueCondition] = []) {
        self.after = after
        self.before = before
        self.values = values
    }

    static func == (lhs: AutomationCondition, rhs: AutomationCondition) -> Bool {
        lhs.after == rhs.after && lhs.before == rhs.before && lhs.values.map(\.text) == rhs.values.map(\.text)
    }

    var hasTime: Bool { after != nil || before != nil }

    static let night = AutomationCondition(after: .sun(.sunset), before: .sun(.sunrise))
    static let day = AutomationCondition(after: .sun(.sunrise), before: .sun(.sunset))

    var wrapsMidnight: Bool {
        guard let after, let before else { return false }
        return after.approximateMinutes > before.approximateMinutes
    }

    var text: String {
        var parts: [String] = []
        switch (after, before) {
        case (let after?, let before?): parts.append("between \(after.text) and \(before.text)")
        case (let after?, nil): parts.append("after \(after.text)")
        case (nil, let before?): parts.append("before \(before.text)")
        case (nil, nil): break
        }
        if !values.isEmpty { parts.append("when " + values.map(\.text).joined(separator: " and ")) }
        return parts.isEmpty ? "always" : "only " + parts.joined(separator: ", ")
    }
}

/// A validated request to create an automation.
struct AutomationSpec {
    let name: String
    let trigger: AutomationTriggerSpec
    /// 1 (Sunday) to 7; empty means every day.
    let weekdays: [Int]
    let scenes: [SceneModel]
    let enabled: Bool
    /// When it may run; nil means always.
    var condition: AutomationCondition?
    /// Seconds after it starts at which HomeKit undoes its actions; nil means never.
    var endAfterSeconds: Double?
}

/// An `HMHome` with its automations and the operations that change them.
protocol AutomationHomeModel: SceneHomeModel {
    /// `HMHome.triggers`.
    var automations: [AutomationModel] { get }
    /// `HMTrigger.enable(_:)`.
    func setEnabled(_ enabled: Bool, for automation: AutomationModel) async throws
    /// `HMHome.addTrigger(_:)`, `HMTrigger.addActionSet(_:)` for each scene, then `enable` when asked.
    func createAutomation(_ spec: AutomationSpec) async throws -> AutomationModel
    /// `HMTrigger.updateName(_:)`.
    func rename(_ automation: AutomationModel, to name: String) async throws
    /// `HMEventTrigger.updateEndEvents(_:)`: replaces the duration end event ("turn off
    /// after") with one of `seconds`, or removes it when nil. Other end events are kept.
    func setEndDuration(_ seconds: Double?, for automation: AutomationModel) async throws
    /// `HMEventTrigger.updateRecurrences(_:)`. Empty means every day.
    func setWeekdays(_ weekdays: [Int], for automation: AutomationModel) async throws
    /// `HMEventTrigger.updatePredicate(_:)`: replaces every condition, or removes them when nil.
    func setCondition(_ condition: AutomationCondition?, for automation: AutomationModel) async throws
    /// `HMEventTrigger.updateEvents(_:)`: replaces every event that starts the automation.
    func setTrigger(_ trigger: AutomationTriggerSpec, for automation: AutomationModel) async throws
    /// `HMTrigger.addActionSet(_:)` and `removeActionSet(_:)`.
    func addScene(_ scene: SceneModel, to automation: AutomationModel) async throws
    func removeScene(_ scene: SceneModel, from automation: AutomationModel) async throws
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
    /// The original is gone and its replacement exists, but was not renamed or enabled.
    case recreatedPartly(name: String, id: String, reason: String)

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
        case .recreatedPartly(let name, _, let reason):
            return "The original was replaced by '\(name)', but naming or enabling the replacement failed: \(reason). Rename and enable it with update_automation and set_automation_enabled"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .notFound(_, let available): return ["automations": available]
        case .ambiguous(_, let candidates): return ["candidates": candidates]
        case .homeNotFound(_, let available), .homeRequired(let available): return ["homes": available]
        case .invalid(let field, _, let fields): return fields.merging(["field": field]) { _, new in new }
        case .sceneNotFound(_, let available): return ["scenes": available]
        case .recreatedPartly(_, let id, _): return ["id": id]
        case .missingAutomation, .nameTaken: return [:]
        }
    }

    var errorDescription: String? { message }
}
