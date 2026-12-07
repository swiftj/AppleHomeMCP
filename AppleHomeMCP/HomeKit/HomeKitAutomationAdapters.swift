import Foundation
import HomeKit

// HomeKit's automations (`HMTrigger`) presented through the protocols in
// Core/Automations, in the same style as HomeKitSceneAdapters.swift.

struct HKAutomation: AutomationModel {
    let trigger: HMTrigger

    var id: String { trigger.uniqueIdentifier.uuidString }
    var name: String { trigger.name }
    var isEnabled: Bool { trigger.isEnabled }
    var lastFired: Date? { trigger.lastFireDate }
    var scenes: [SceneModel] { trigger.actionSets.map(HKScene.init) }

    var kind: AutomationKind {
        if let timer = trigger as? HMTimerTrigger {
            return .timer(fireDate: timer.fireDate, recurrence: timer.recurrence.flatMap(Self.recurrenceText))
        }
        if let event = trigger as? HMEventTrigger {
            return .event(events: event.events.map(Self.event),
                          endEvents: event.endEvents.map(Self.event),
                          conditions: event.predicate?.predicateFormat,
                          weekdays: (event.recurrences ?? []).compactMap(\.weekday).sorted(),
                          once: event.executeOnce)
        }
        return .other(String(describing: type(of: trigger)))
    }

    /// "every 1 day", "every 2 hours": the one unit a timer trigger repeats on.
    private static func recurrenceText(_ components: DateComponents) -> String? {
        let units: [(Int?, String)] = [(components.month, "month"), (components.weekOfYear, "week"), (components.day, "day"),
                                       (components.hour, "hour"), (components.minute, "minute")]
        let parts = units.compactMap { count, unit -> String? in
            guard let count, count > 0 else { return nil }
            return "\(count) \(unit)\(count == 1 ? "" : "s")"
        }
        return parts.isEmpty ? nil : "every " + parts.joined(separator: " ")
    }

    private static func watched(_ characteristic: HMCharacteristic) -> AutomationCharacteristic {
        let service = characteristic.service
        return AutomationCharacteristic(characteristic: HKCharacteristic(characteristic: characteristic),
                                        service: service.map(HKService.init),
                                        accessory: service?.accessory.map(HKAccessory.init))
    }

    private static func minutes(_ offset: DateComponents?) -> Int {
        guard let offset else { return 0 }
        return (offset.hour ?? 0) * 60 + (offset.minute ?? 0)
    }

    private static func event(_ event: HMEvent) -> AutomationEvent {
        switch event {
        case let event as HMCharacteristicEvent<NSCopying>:
            return .characteristic(watched(event.characteristic), value: event.triggerValue)
        case let event as HMCharacteristicThresholdRangeEvent:
            return .range(watched(event.characteristic), minimum: event.thresholdRange.minValue?.doubleValue,
                          maximum: event.thresholdRange.maxValue?.doubleValue)
        case let event as HMCalendarEvent:
            return .time(hour: event.fireDateComponents.hour ?? 0, minute: event.fireDateComponents.minute ?? 0)
        case let event as HMSignificantTimeEvent:
            return .sun(event.significantEvent == .sunrise ? .sunrise : .sunset, offsetMinutes: minutes(event.offset))
        case let event as HMPresenceEvent:
            return .presence(presenceText(event))
        case is HMLocationEvent:
            return .location("someone arrives at or leaves a location")
        case let event as HMDurationEvent:
            return .duration(seconds: event.duration)
        default:
            return .other(String(describing: type(of: event)))
        }
    }

    private static func presenceText(_ event: HMPresenceEvent) -> String {
        let who: String
        switch event.presenceUserType {
        case .currentUser: who = "this user"
        case .homeUsers: who = "anyone in the home"
        case .customUsers: who = "one of the chosen people"
        @unknown default: who = "someone"
        }
        switch event.presenceEventType {
        case .everyEntry: return "\(who) arrives home"
        case .everyExit: return "\(who) leaves home"
        case .firstEntry: return "the first person arrives home (\(who))"
        case .lastExit: return "the last person leaves home (\(who))"
        @unknown default: return "presence changes (\(who))"
        }
    }
}

/// An automation that did not come from this home, or a trigger HomeKit cannot build.
struct AutomationAdapterError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension HKHome: AutomationHomeModel {
    var automations: [AutomationModel] { home.triggers.map(HKAutomation.init) }

    private func hmTrigger(_ automation: AutomationModel) throws -> HMTrigger {
        if let trigger = home.triggers.first(where: { $0.uniqueIdentifier.uuidString == automation.id }) { return trigger }
        throw AutomationAdapterError(message: "Automation '\(automation.name)' is no longer in the home")
    }

    private func hmEvent(_ spec: AutomationTriggerSpec) throws -> HMEvent {
        switch spec {
        case .time(let hour, let minute):
            return HMCalendarEvent(fire: DateComponents(hour: hour, minute: minute))
        case .sun(let sun, let offsetMinutes):
            // Truncating division and remainder keep the sign on both parts.
            let offset = offsetMinutes == 0 ? nil : DateComponents(hour: offsetMinutes / 60, minute: offsetMinutes % 60)
            return HMSignificantTimeEvent(significantEvent: sun == .sunrise ? .sunrise : .sunset, offset: offset)
        case .characteristic(let characteristic, let value):
            guard let hmCharacteristic = (characteristic as? HKCharacteristic)?.characteristic else {
                throw AutomationAdapterError(message: "The characteristic is not one HomeKit handed out")
            }
            guard let copyable = value as AnyObject as? NSCopying else {
                throw AutomationAdapterError(message: "The value \(value) cannot be used as a trigger value")
            }
            return HMCharacteristicEvent<NSCopying>(characteristic: hmCharacteristic, triggerValue: copyable)
        case .presence(let kind, let who):
            let type: HMPresenceEventType
            switch kind {
            case .arrives: type = .everyEntry
            case .leaves: type = .everyExit
            case .firstArrives: type = .firstEntry
            case .lastLeaves: type = .lastExit
            }
            return HMPresenceEvent(presenceEventType: type, presenceUserType: who == .me ? .currentUser : .homeUsers)
        }
    }

    @MainActor
    func setEnabled(_ enabled: Bool, for automation: AutomationModel) async throws {
        try await hmTrigger(automation).enable(enabled)
    }

    @MainActor
    func createAutomation(_ spec: AutomationSpec) async throws -> AutomationModel {
        let sets = try spec.scenes.map { scene -> HMActionSet in
            guard let set = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == scene.id }) else {
                throw AutomationAdapterError(message: "Scene '\(scene.name)' is no longer in the home")
            }
            return set
        }
        let recurrences = spec.weekdays.isEmpty ? nil : spec.weekdays.map { DateComponents(weekday: $0) }
        let trigger = HMEventTrigger(name: spec.name, events: [try hmEvent(spec.trigger)],
                                     end: spec.endAfterSeconds.map { [HMDurationEvent(duration: $0)] },
                                     recurrences: recurrences, predicate: try spec.condition.map(Self.predicate))
        try await home.addTrigger(trigger)
        do {
            for set in sets { try await trigger.addActionSet(set) }
        } catch {
            // Do not leave a half-made automation behind.
            try? await home.removeTrigger(trigger)
            throw error
        }
        if spec.enabled {
            do {
                try await trigger.enable(true)
            } catch {
                // The automation exists; the caller sees enabled: false and says so.
                log("  -> Could not enable automation '\(spec.name)': \(error.localizedDescription)")
            }
        }
        return HKAutomation(trigger: trigger)
    }

    private static func sunEvent(_ sun: SunEvent) -> HMSignificantTimeEvent {
        HMSignificantTimeEvent(significantEvent: sun == .sunrise ? .sunrise : .sunset, offset: nil)
    }

    private static func after(_ point: AutomationTimePoint) -> NSPredicate {
        switch point {
        case .sun(let sun): return HMEventTrigger.predicateForEvaluatingTriggerOccurring(afterSignificantEvent: sunEvent(sun))
        case .time(let hour, let minute): return HMEventTrigger.predicateForEvaluatingTrigger(occurringAfter: DateComponents(hour: hour, minute: minute))
        }
    }

    private static func before(_ point: AutomationTimePoint) -> NSPredicate {
        switch point {
        case .sun(let sun): return HMEventTrigger.predicateForEvaluatingTriggerOccurring(beforeSignificantEvent: sunEvent(sun))
        case .time(let hour, let minute): return HMEventTrigger.predicateForEvaluatingTrigger(occurringBefore: DateComponents(hour: hour, minute: minute))
        }
    }

    /// Two sun events or two clock times use HomeKit's own "between" predicates. A sun
    /// event paired with a clock time has no "between" form, so it is a compound: "or"
    /// when the window runs past midnight. On 7 December 2026 `updatePredicate` on an
    /// automation made in the Home app was refused (Request not handled) with both the
    /// compound and the "between" form; see ROADMAP.md.
    static func predicate(_ condition: AutomationCondition) throws -> NSPredicate {
        var parts: [NSPredicate] = []
        if let time = timePredicate(condition) { parts.append(time) }
        for check in condition.values {
            guard let characteristic = (check.characteristic as? HKCharacteristic)?.characteristic else {
                throw AutomationAdapterError(message: "The characteristic in the condition is not one HomeKit handed out")
            }
            let relation: NSComparisonPredicate.Operator
            switch check.comparison {
            case .equals: relation = .equalTo
            case .notEquals: relation = .notEqualTo
            case .lessThan: relation = .lessThan
            case .lessOrEqual: relation = .lessThanOrEqualTo
            case .greaterThan: relation = .greaterThan
            case .greaterOrEqual: relation = .greaterThanOrEqualTo
            }
            parts.append(HMEventTrigger.predicateForEvaluatingTrigger(characteristic, relatedBy: relation, toValue: check.value))
        }
        switch parts.count {
        case 0: return NSPredicate(value: true)
        case 1: return parts[0]
        default: return NSCompoundPredicate(andPredicateWithSubpredicates: parts)
        }
    }

    private static func timePredicate(_ condition: AutomationCondition) -> NSPredicate? {
        switch (condition.after, condition.before) {
        case (.sun(let start)?, .sun(let end)?):
            return HMEventTrigger.predicate(forEvaluatingTriggerOccurringBetweenSignificantEvent: sunEvent(start), secondSignificantEvent: sunEvent(end))
        case (.time(let startHour, let startMinute)?, .time(let endHour, let endMinute)?):
            return HMEventTrigger.predicateForEvaluatingTriggerOccurringBetweenDate(
                with: DateComponents(hour: startHour, minute: startMinute),
                secondDateWith: DateComponents(hour: endHour, minute: endMinute))
        case (let start?, let end?):
            let parts = [after(start), before(end)]
            return condition.wrapsMidnight ? NSCompoundPredicate(orPredicateWithSubpredicates: parts)
                                           : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
        case (let start?, nil): return after(start)
        case (nil, let end?): return before(end)
        case (nil, nil): return nil
        }
    }

    private func eventTrigger(_ automation: AutomationModel) throws -> HMEventTrigger {
        guard let trigger = try hmTrigger(automation) as? HMEventTrigger else {
            throw AutomationAdapterError(message: "Automation '\(automation.name)' is not an event automation")
        }
        return trigger
    }

    private func actionSet(_ scene: SceneModel) throws -> HMActionSet {
        guard let set = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == scene.id }) else {
            throw AutomationAdapterError(message: "Scene '\(scene.name)' is no longer in the home")
        }
        return set
    }

    @MainActor
    func rename(_ automation: AutomationModel, to name: String) async throws {
        try await hmTrigger(automation).updateName(name)
    }

    @MainActor
    func setEndDuration(_ seconds: Double?, for automation: AutomationModel) async throws {
        let trigger = try eventTrigger(automation)
        var endEvents = trigger.endEvents.filter { !($0 is HMDurationEvent) }
        if let seconds { endEvents.append(HMDurationEvent(duration: seconds)) }
        try await trigger.updateEndEvents(endEvents)
    }

    @MainActor
    func setWeekdays(_ weekdays: [Int], for automation: AutomationModel) async throws {
        try await eventTrigger(automation).updateRecurrences(weekdays.isEmpty ? nil : weekdays.map { DateComponents(weekday: $0) })
    }

    @MainActor
    func setCondition(_ condition: AutomationCondition?, for automation: AutomationModel) async throws {
        try await eventTrigger(automation).updatePredicate(try condition.map(Self.predicate))
    }

    @MainActor
    func setTrigger(_ trigger: AutomationTriggerSpec, for automation: AutomationModel) async throws {
        try await eventTrigger(automation).updateEvents([try hmEvent(trigger)])
    }

    @MainActor
    func addScene(_ scene: SceneModel, to automation: AutomationModel) async throws {
        try await hmTrigger(automation).addActionSet(try actionSet(scene))
    }

    @MainActor
    func removeScene(_ scene: SceneModel, from automation: AutomationModel) async throws {
        let trigger = try hmTrigger(automation)
        guard let set = trigger.actionSets.first(where: { $0.uniqueIdentifier.uuidString == scene.id }) else { return }
        try await trigger.removeActionSet(set)
    }

    @MainActor
    func deleteAutomation(_ automation: AutomationModel) async throws {
        try await home.removeTrigger(try hmTrigger(automation))
    }
}

extension HomeKitManager {
    /// The homes with their automations, as they are right now.
    func automationHomes() -> [AutomationHomeModel] {
        homeManager.homes.map(HKHome.init)
    }
}
