import Foundation

/// Lists, explains, switches, creates and deletes automations through the model
/// protocols. Everything the automation tools do that can be tested without HomeKit.
@MainActor
enum AutomationAccess {
    private static let dayNames = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    private static func same(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    private static func timestamp(_ date: Date) -> String { RecorderDate.string(date) }

    // MARK: - Describing triggers

    private static func name(of watched: AutomationCharacteristic) -> (device: String, characteristic: String, entry: HAPCharacteristicEntry?) {
        let entry = HAPCatalogue.characteristic(uuid: watched.characteristic.typeUUID)
        return (watched.accessory?.name ?? "a device", HAPCatalogue.characteristicName(for: watched.characteristic.typeUUID), entry)
    }

    private static func show(_ value: Any?, entry: HAPCharacteristicEntry?) -> String {
        if let label = SceneAccess.label(for: value, entry: entry) { return label }
        if let number = value as? NSNumber { return MCPJSON.isBoolean(number) ? (number.boolValue ? "true" : "false") : number.stringValue }
        return value.map { String(describing: $0) } ?? "any value"
    }

    /// One event as a sentence fragment and as JSON.
    static func describe(_ event: AutomationEvent) -> (text: String, json: [String: Any]) {
        func watchedJSON(_ watched: AutomationCharacteristic) -> [String: Any] {
            ["device": watched.accessory?.name ?? NSNull(), "deviceId": watched.accessory?.id ?? NSNull(),
             "room": watched.accessory?.room?.name ?? NSNull(), "service": watched.service?.name ?? NSNull(),
             "characteristic": HAPCatalogue.characteristicName(for: watched.characteristic.typeUUID)]
        }
        switch event {
        case .characteristic(let watched, let value):
            let (device, characteristic, entry) = name(of: watched)
            var json = watchedJSON(watched)
            json["type"] = "characteristic"
            json["value"] = value.map { CharacteristicValue.json($0, kind: CharacteristicValue.kind(metadataFormat: watched.characteristic.metadata?.format, catalogue: entry)) } ?? NSNull()
            if let label = SceneAccess.label(for: value, entry: entry) { json["label"] = label }
            let text = value == nil ? "\(device) \(characteristic) changes" : "\(device) \(characteristic) becomes \(show(value, entry: entry))"
            return (text, json)
        case .range(let watched, let minimum, let maximum):
            let (device, characteristic, _) = name(of: watched)
            var json = watchedJSON(watched)
            json["type"] = "range"
            json["minimum"] = minimum ?? NSNull()
            json["maximum"] = maximum ?? NSNull()
            let range: String
            switch (minimum, maximum) {
            case let (low?, high?): range = "is between \(low) and \(high)"
            case let (low?, nil): range = "rises to \(low) or above"
            case let (nil, high?): range = "falls to \(high) or below"
            default: range = "changes"
            }
            return ("\(device) \(characteristic) \(range)", json)
        case .time(let hour, let minute):
            let time = String(format: "%02d:%02d", hour, minute)
            return ("at \(time)", ["type": "time", "time": time])
        case .sun(let sun, let offset):
            let text = offset == 0 ? "at \(sun.rawValue)" : "\(abs(offset)) minutes \(offset < 0 ? "before" : "after") \(sun.rawValue)"
            return (text, ["type": sun.rawValue, "offsetMinutes": offset])
        case .presence(let text): return (text, ["type": "presence", "description": text])
        case .location(let text): return (text, ["type": "location", "description": text])
        case .duration(let seconds): return ("after \(Int(seconds)) seconds", ["type": "duration", "seconds": seconds])
        case .other(let name): return (name, ["type": "other", "description": name])
        }
    }

    private static func days(_ weekdays: [Int]) -> String? {
        let valid = weekdays.filter { (1...7).contains($0) }.sorted()
        guard !valid.isEmpty, valid.count < 7 else { return nil }
        return valid.map { dayNames[$0 - 1].capitalized }.joined(separator: ", ")
    }

    /// The trigger in one line, such as "When Front Door LockCurrentState becomes unsecured, on Mon, Tue".
    static func triggerSummary(_ kind: AutomationKind) -> String {
        switch kind {
        case .timer(let fireDate, let recurrence):
            return "Timer: next at \(timestamp(fireDate))" + (recurrence.map { ", repeating \($0)" } ?? ", once")
        case .event(let events, _, let conditions, let weekdays, let once):
            var text = events.isEmpty ? "No trigger events reported by HomeKit" : "When " + events.map { describe($0).text }.joined(separator: ", or ")
            if let days = days(weekdays) { text += ", on \(days)" }
            if conditions != nil { text += ", with conditions" }
            if once { text += ", once" }
            return text
        case .other(let name):
            return name
        }
    }

    // MARK: - Listing and finding

    static func summary(_ automation: AutomationModel) -> [String: Any] {
        [
            "id": automation.id,
            "name": automation.name,
            "enabled": automation.isEnabled,
            "trigger": triggerSummary(automation.kind),
            "scenes": automation.scenes.map { $0.kind == .triggerOwned ? "(its own \($0.actions.count) action\($0.actions.count == 1 ? "" : "s"))" : $0.name },
            "lastFired": automation.lastFired.map(timestamp) ?? NSNull()
        ]
    }

    static func list(_ homes: [AutomationHomeModel]) -> [[String: Any]] {
        homes.map { home in
            ["home": home.name, "homeId": home.id,
             "automations": home.automations
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.map(summary)]
        }
    }

    private static func string(_ key: String, in arguments: [String: Any]) throws -> String? {
        guard let raw = arguments[key], !(raw is NSNull) else { return nil }
        guard let text = raw as? String else { throw AutomationError.invalid(field: key, reason: "expected a string") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func home(_ query: String?, in homes: [AutomationHomeModel]) throws -> AutomationHomeModel {
        if let query {
            guard let home = homes.first(where: { same($0.name, query) || same($0.id, query) }) else {
                throw AutomationError.homeNotFound(home: query, available: homes.map(\.name))
            }
            return home
        }
        if homes.count == 1 { return homes[0] }
        guard let primary = homes.first(where: \.isPrimary) else { throw AutomationError.homeRequired(available: homes.map(\.name)) }
        return primary
    }

    /// Finds an automation by `id` in any home, or by `name`, optionally within `home`.
    static func find(_ arguments: [String: Any], in homes: [AutomationHomeModel]) throws -> ResolvedAutomation {
        if let id = try string("id", in: arguments) {
            for home in homes {
                if let found = home.automations.first(where: { same($0.id, id) }) { return ResolvedAutomation(home: home, automation: found) }
            }
            throw AutomationError.notFound(query: id, available: homes.flatMap { $0.automations.map(\.name) })
        }
        guard let name = try string("name", in: arguments) else { throw AutomationError.missingAutomation }
        var searched = homes
        if let home = try string("home", in: arguments) { searched = [try self.home(home, in: homes)] }
        let matches = searched.flatMap { home in
            home.automations.filter { same($0.name, name) }.map { ResolvedAutomation(home: home, automation: $0) }
        }
        switch matches.count {
        case 1: return matches[0]
        case 0: throw AutomationError.notFound(query: name, available: searched.flatMap { $0.automations.map(\.name) })
        default:
            throw AutomationError.ambiguous(name: name, candidates: matches.map { ["id": $0.automation.id, "home": $0.home.name] })
        }
    }

    // MARK: - Detail

    static func describe(_ resolved: ResolvedAutomation) -> [String: Any] {
        let automation = resolved.automation
        var result = summary(automation)
        result["home"] = resolved.home.name
        switch automation.kind {
        case .timer(let fireDate, let recurrence):
            result["type"] = "timer"
            result["fireDate"] = timestamp(fireDate)
            result["recurrence"] = recurrence ?? NSNull()
        case .event(let events, let endEvents, let conditions, let weekdays, let once):
            result["type"] = "event"
            result["events"] = events.map { describe($0).json }
            result["endEvents"] = endEvents.map { describe($0).json }
            result["conditions"] = conditions ?? NSNull()
            result["days"] = weekdays.filter { (1...7).contains($0) }.sorted().map { dayNames[$0 - 1] }
            result["once"] = once
        case .other(let name):
            result["type"] = "other"
            result["description"] = name
        }
        result["scenes"] = automation.scenes.map { scene -> [String: Any] in
            var entry = SceneAccess.summary(scene)
            entry["ownedByAutomation"] = scene.kind == .triggerOwned
            entry["actions"] = SceneAccess.ordered(scene.actions).map(SceneAccess.entry(for:))
            return entry
        }
        if automation.scenes.allSatisfy({ $0.actions.isEmpty }) {
            result["note"] = "HomeKit reports no actions for this automation. It may have been converted to a shortcut in the Home app, which third-party apps cannot see."
        }
        return result
    }

    // MARK: - Enabling

    static func setEnabled(_ enabled: Bool, for resolved: ResolvedAutomation) async throws -> [String: Any] {
        let was = resolved.automation.isEnabled
        if was != enabled { try await resolved.home.setEnabled(enabled, for: resolved.automation) }
        let now = (resolved.home.automations.first { $0.id == resolved.automation.id } ?? resolved.automation).isEnabled
        return ["success": true, "id": resolved.automation.id, "name": resolved.automation.name, "home": resolved.home.name,
                "previous": was, "requested": enabled, "enabled": now, "confirmed": now == enabled, "changed": was != enabled]
    }

    // MARK: - Creating and deleting

    private static func weekdays(_ arguments: [String: Any]) throws -> [Int] {
        guard let raw = arguments["days"], !(raw is NSNull) else { return [] }
        guard let list = raw as? [String] else { throw AutomationError.invalid(field: "days", reason: "expected a list such as [\"mon\", \"tue\"]") }
        var result: [Int] = []
        for item in list {
            let key = String(item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().prefix(3))
            guard let index = dayNames.firstIndex(of: key) else {
                throw AutomationError.invalid(field: "days", reason: "'\(item)' is not a day; use \(dayNames.joined(separator: ", "))")
            }
            if !result.contains(index + 1) { result.append(index + 1) }
        }
        return result.sorted()
    }

    private static func trigger(_ arguments: [String: Any], home: AutomationHomeModel) throws -> AutomationTriggerSpec {
        guard let type = try string("type", in: arguments)?.lowercased() else {
            throw AutomationError.invalid(field: "trigger", reason: "give 'type': time, sunrise, sunset, characteristic or presence")
        }
        switch type {
        case "time":
            let parts = (try string("time", in: arguments) ?? "").split(separator: ":").map { Int($0) }
            guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0...23).contains(hour), (0...59).contains(minute) else {
                throw AutomationError.invalid(field: "time", reason: "expected 24-hour HH:MM, such as 07:30")
            }
            return .time(hour: hour, minute: minute)
        case "sunrise", "sunset":
            var offset = 0
            if let raw = arguments["offset_minutes"], !(raw is NSNull) {
                guard let number = raw as? NSNumber, !MCPJSON.isBoolean(number), let value = Int(exactly: number.doubleValue), abs(value) <= 720 else {
                    throw AutomationError.invalid(field: "offset_minutes", reason: "expected whole minutes between -720 and 720")
                }
                offset = value
            }
            return .sun(type == "sunrise" ? .sunrise : .sunset, offsetMinutes: offset)
        case "characteristic":
            guard let query = try string("characteristic", in: arguments) else {
                throw AutomationError.invalid(field: "characteristic", reason: "give the characteristic to watch, such as MotionDetected")
            }
            guard let raw = arguments["value"], !(raw is NSNull) else {
                throw AutomationError.invalid(field: "value", reason: "give the value that starts the automation")
            }
            let watched = try deviceValue(arguments, query: query, raw: raw, home: home, field: "trigger")
            guard watched.located.characteristic.properties.notifying else {
                throw AutomationError.invalid(field: "characteristic", reason: "\(watched.located.name) on '\(watched.device)' does not report changes, so it cannot start an automation")
            }
            return .characteristic(watched.located.characteristic, value: watched.value)
        case "presence":
            let names = PresenceEventKind.allCases.map(\.rawValue).joined(separator: ", ")
            guard let event = try string("event", in: arguments).flatMap({ PresenceEventKind(rawValue: $0.lowercased()) }) else {
                throw AutomationError.invalid(field: "event", reason: "give one of: \(names)")
            }
            var who = PresenceWho.anyone
            if let raw = try string("who", in: arguments) {
                guard let found = PresenceWho(rawValue: raw.lowercased()) else {
                    throw AutomationError.invalid(field: "who", reason: "expected anyone (everyone in the home) or me (the user this Mac is signed in as)")
                }
                who = found
            }
            return .presence(event, who: who)
        default:
            throw AutomationError.invalid(field: "type", reason: "'\(type)' cannot be created here; use time, sunrise, sunset, characteristic or presence")
        }
    }

    /// A device, one of its characteristics and a value for it, from `id` or `name`
    /// (with `room`), `service`, and the given characteristic and value.
    private static func deviceValue(_ arguments: [String: Any], query: String, raw: Any, home: AutomationHomeModel,
                                    field: String) throws -> (located: LocatedCharacteristic, device: String, value: Any) {
        do {
            var addressing = arguments
            addressing.removeValue(forKey: "service")
            let device = try DeviceResolver(homes: [home]).resolve(DeviceSelector(arguments: addressing))
            let located = try CharacteristicAccess.locate(query, on: device, service: try string("service", in: arguments))
            guard let kind = located.kind else { throw CharacteristicError.unsupportedFormat(name: located.name, format: "unknown") }
            let value = try CharacteristicValue.coerce(raw, name: located.name, kind: kind,
                                                       metadata: located.characteristic.metadata, catalogue: located.entry)
            return (located, device.accessory.name, value)
        } catch let error as AddressingError {
            throw AutomationError.invalid(field: field, reason: error.message, fields: error.fields)
        } catch let error as CharacteristicError {
            throw AutomationError.invalid(field: field, reason: error.message, fields: error.fields)
        }
    }

    /// One entry of `condition.devices`.
    private static func valueCondition(_ raw: Any, home: AutomationHomeModel) throws -> AutomationValueCondition {
        let field = "condition.devices"
        guard let entry = raw as? [String: Any] else {
            throw AutomationError.invalid(field: field, reason: "each entry is an object with a device ('id' or 'name'), 'characteristic' and 'value'")
        }
        guard let query = try string("characteristic", in: entry) else {
            throw AutomationError.invalid(field: field, reason: "give the 'characteristic' to check, such as LockCurrentState")
        }
        guard let rawValue = entry["value"], !(rawValue is NSNull) else {
            throw AutomationError.invalid(field: field, reason: "give the 'value' to compare \(query) with")
        }
        var comparison = ValueComparison.equals
        if let text = try string("comparison", in: entry) {
            guard let found = ValueComparison(argument: text) else {
                throw AutomationError.invalid(field: field, reason: "'\(text)' is not a comparison; use \(ValueComparison.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            comparison = found
        }
        let checked = try deviceValue(entry, query: query, raw: rawValue, home: home, field: field)
        if comparison.isOrdered {
            guard let number = checked.value as? NSNumber, !MCPJSON.isBoolean(number) else {
                throw AutomationError.invalid(field: field, reason: "\(comparison.rawValue) needs a number; \(checked.located.name) on '\(checked.device)' is not one")
            }
        }
        let text = "\(checked.device) \(checked.located.name) \(comparison.symbol) \(show(checked.value, entry: checked.located.entry))"
        return AutomationValueCondition(characteristic: checked.located.characteristic, comparison: comparison, value: checked.value, text: text)
    }

    private static func scenes(_ wanted: [String], among available: [SceneModel]) throws -> [SceneModel] {
        try wanted.map { query -> SceneModel in
            let matches = available.filter { same($0.id, query) || same($0.name, query) }
            guard let scene = matches.first, matches.count == 1 else {
                if matches.count > 1 { throw AutomationError.invalid(field: "scenes", reason: "\(matches.count) scenes are named '\(query)'; use the id") }
                throw AutomationError.sceneNotFound(query: query, available: available.map(\.name))
            }
            return scene
        }
    }

    /// `end_after_seconds`: nil when absent; 0 means none.
    private static func endSeconds(_ arguments: [String: Any]) throws -> Double? {
        guard let raw = arguments["end_after_seconds"], !(raw is NSNull) else { return nil }
        guard let number = raw as? NSNumber, !MCPJSON.isBoolean(number), number.doubleValue.isFinite, number.doubleValue >= 0 else {
            throw AutomationError.invalid(field: "end_after_seconds", reason: "expected a number of seconds, or 0 for none")
        }
        return number.doubleValue
    }

    enum ConditionArgument: Equatable {
        case absent, remove
        case set(AutomationCondition)
    }

    private static func timePoint(_ raw: Any?, field: String) throws -> AutomationTimePoint? {
        guard let raw, !(raw is NSNull) else { return nil }
        let reason = "expected sunrise, sunset or 24-hour HH:MM"
        guard let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            throw AutomationError.invalid(field: field, reason: reason)
        }
        if let sun = SunEvent(rawValue: text) { return .sun(sun) }
        let parts = text.split(separator: ":").map { Int($0) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0...23).contains(hour), (0...59).contains(minute) else {
            throw AutomationError.invalid(field: field, reason: reason)
        }
        return .time(hour: hour, minute: minute)
    }

    /// `condition`: "night", "day", "none", or an object with a time window (`after`
    /// and/or `before`, each sunrise, sunset or HH:MM, or `time`: night or day) and/or
    /// `devices`: values that must hold. `home` is needed to find the devices.
    static func condition(_ arguments: [String: Any], home: AutomationHomeModel? = nil) throws -> ConditionArgument {
        guard let raw = arguments["condition"], !(raw is NSNull) else { return .absent }
        if let text = raw as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "night": return .set(.night)
            case "day": return .set(.day)
            case "none", "always": return .remove
            default: break
            }
        }
        guard let object = raw as? [String: Any] else {
            throw AutomationError.invalid(field: "condition", reason: "expected night, day, none, or an object with 'after' and/or 'before' (sunrise, sunset or HH:MM), 'time' (night or day) and/or 'devices'")
        }
        var after = try timePoint(object["after"], field: "condition.after")
        var before = try timePoint(object["before"], field: "condition.before")
        if let time = try string("time", in: object)?.lowercased() {
            guard after == nil, before == nil else {
                throw AutomationError.invalid(field: "condition.time", reason: "give 'time' or 'after'/'before', not both")
            }
            switch time {
            case "night": (after, before) = (AutomationCondition.night.after, AutomationCondition.night.before)
            case "day": (after, before) = (AutomationCondition.day.after, AutomationCondition.day.before)
            default: throw AutomationError.invalid(field: "condition.time", reason: "expected night or day")
            }
        }
        var values: [AutomationValueCondition] = []
        if let rawDevices = object["devices"], !(rawDevices is NSNull) {
            guard let list = rawDevices as? [Any] else {
                throw AutomationError.invalid(field: "condition.devices", reason: "expected a list of device value checks")
            }
            guard let home else { throw AutomationError.invalid(field: "condition.devices", reason: "no home to find the devices in") }
            values = try list.map { try valueCondition($0, home: home) }
        }
        let condition = AutomationCondition(after: after, before: before, values: values)
        guard condition.hasTime || !values.isEmpty else {
            throw AutomationError.invalid(field: "condition", reason: "give 'after', 'before', 'time' or 'devices'")
        }
        guard after == nil || after != before else {
            throw AutomationError.invalid(field: "condition", reason: "'after' and 'before' are the same")
        }
        return .set(condition)
    }

    /// Validates a `create_automation` call. Nothing is created.
    static func plan(_ arguments: [String: Any], in homes: [AutomationHomeModel]) throws -> (home: AutomationHomeModel, spec: AutomationSpec) {
        let home = try self.home(try string("home", in: arguments), in: homes)
        guard let name = try string("name", in: arguments) else { throw AutomationError.invalid(field: "name", reason: "give the new automation a name") }
        if home.automations.contains(where: { same($0.name, name) }) { throw AutomationError.nameTaken(name: name) }
        guard let triggerArguments = arguments["trigger"] as? [String: Any] else {
            throw AutomationError.invalid(field: "trigger", reason: "expected an object with 'type'")
        }
        let trigger = try self.trigger(triggerArguments, home: home)

        guard let wanted = arguments["scenes"] as? [String], !wanted.isEmpty else {
            throw AutomationError.invalid(field: "scenes", reason: "give at least one scene id or name to run")
        }
        let scenes = try self.scenes(wanted, among: home.scenes.filter { $0.kind != .triggerOwned })

        var enabled = true
        if let raw = arguments["enabled"], !(raw is NSNull) {
            guard let number = raw as? NSNumber, MCPJSON.isBoolean(number) else { throw AutomationError.invalid(field: "enabled", reason: "expected true or false") }
            enabled = number.boolValue
        }
        var condition: AutomationCondition?
        if case .set(let wanted) = try self.condition(arguments, home: home) { condition = wanted }
        let seconds = try endSeconds(arguments)
        return (home, AutomationSpec(name: name, trigger: trigger, weekdays: try weekdays(triggerArguments), scenes: scenes, enabled: enabled,
                                     condition: condition, endAfterSeconds: seconds.flatMap { $0 > 0 ? $0 : nil }))
    }

    /// What a spec will create, for a dry run and for the result.
    /// The event a trigger spec will become, for describing it.
    nonisolated static func event(for trigger: AutomationTriggerSpec, home: AutomationHomeModel) -> AutomationEvent {
        switch trigger {
        case .time(let hour, let minute): return .time(hour: hour, minute: minute)
        case .sun(let sun, let offset): return .sun(sun, offsetMinutes: offset)
        case .presence(let kind, let who): return .presence(kind.text(who))
        case .characteristic(let characteristic, let value):
            let owner = home.accessories.lazy.compactMap { accessory -> (AccessoryModel, ServiceModel)? in
                accessory.services.first { $0.characteristics.contains { $0.id == characteristic.id } }.map { (accessory, $0) }
            }.first
            return .characteristic(AutomationCharacteristic(characteristic: characteristic, service: owner?.1, accessory: owner?.0), value: value)
        }
    }

    static func describe(_ spec: AutomationSpec, home: AutomationHomeModel) -> [String: Any] {
        let event = self.event(for: spec.trigger, home: home)
        return [
            "name": spec.name, "home": home.name, "enabled": spec.enabled,
            "trigger": triggerSummary(.event(events: [event], endEvents: [], conditions: nil, weekdays: spec.weekdays, once: false)),
            "event": describe(event).json,
            "days": spec.weekdays.map { dayNames[$0 - 1] },
            "scenes": spec.scenes.map { ["id": $0.id, "name": $0.name] },
            "condition": spec.condition.map { $0.text as Any } ?? NSNull(),
            "endAfterSeconds": spec.endAfterSeconds.map { $0 as Any } ?? NSNull()
        ]
    }

    static func create(_ arguments: [String: Any], in homes: [AutomationHomeModel], dryRun: Bool) async throws -> [String: Any] {
        let (home, spec) = try plan(arguments, in: homes)
        var result = describe(spec, home: home)
        result["dryRun"] = dryRun
        guard !dryRun else { return result }
        let created = try await home.createAutomation(spec)
        result["success"] = true
        result["id"] = created.id
        result["enabled"] = created.isEnabled
        if created.isEnabled != spec.enabled {
            result["note"] = "The automation was created but could not be enabled. Event automations need a home hub (Apple TV or HomePod)."
        }
        return result
    }

    // MARK: - Updating

    /// The seconds of the automation's duration end event, if it has one.
    static func endDuration(_ automation: AutomationModel) -> Double? {
        guard case .event(_, let endEvents, _, _, _) = automation.kind else { return nil }
        for case .duration(let seconds) in endEvents { return seconds }
        return nil
    }

    /// `update_automation`: rename, trigger, turn-off time, days, condition, scenes added
    /// and removed. Fields not given are left alone. With `recreate`, a replacement is
    /// built with the result and the original is deleted once the replacement exists.
    static func update(_ arguments: [String: Any], in homes: [AutomationHomeModel], dryRun: Bool) async throws -> [String: Any] {
        let plan = try planUpdate(arguments, in: homes)
        var result = plan.result
        result["dryRun"] = dryRun
        guard !dryRun else { return result }
        for step in plan.steps { try await step() }
        result["success"] = true
        if let replaced = plan.replacement.id {
            result["previousId"] = plan.id
            result["id"] = replaced
        }
        if let now = plan.home.automations.first(where: { $0.id == plan.replacement.id ?? plan.id }) {
            result["enabled"] = now.isEnabled
            result["trigger"] = triggerSummary(now.kind)
            result["scenes"] = now.scenes.map { $0.kind == .triggerOwned ? "(its own actions)" : $0.name }
        }
        return result
    }

    /// The changes an `update_automation` call would make, in words, for the change log.
    static func planChanges(_ arguments: [String: Any], in homes: [AutomationHomeModel]) throws -> [String] {
        try planUpdate(arguments, in: homes).result["changes"] as? [String] ?? []
    }

    /// The id of the automation that replaced the original, once a recreate has run.
    private final class Replacement {
        var id: String?
    }

    private struct UpdatePlan {
        let home: AutomationHomeModel
        let id: String
        let result: [String: Any]
        let steps: [@MainActor () async throws -> Void]
        let replacement: Replacement
    }

    /// An existing event as something `createAutomation` can build, when it is one.
    private static func spec(for event: AutomationEvent) -> AutomationTriggerSpec? {
        switch event {
        case .characteristic(let watched, let value?): return .characteristic(watched.characteristic, value: value)
        case .time(let hour, let minute): return .time(hour: hour, minute: minute)
        case .sun(let sun, let offset): return .sun(sun, offsetMinutes: offset)
        default: return nil
        }
    }

    private static func boolean(_ key: String, in arguments: [String: Any]) throws -> Bool {
        guard let raw = arguments[key], !(raw is NSNull) else { return false }
        guard let number = raw as? NSNumber, MCPJSON.isBoolean(number) else { throw AutomationError.invalid(field: key, reason: "expected true or false") }
        return number.boolValue
    }

    private static func planUpdate(_ arguments: [String: Any], in homes: [AutomationHomeModel]) throws -> UpdatePlan {
        let resolved = try find(arguments, in: homes)
        let automation = resolved.automation, home = resolved.home
        let newName = try string("new_name", in: arguments)
        let seconds = try endSeconds(arguments).map { $0 > 0 ? $0 : nil }
        let recreate = try boolean("recreate", in: arguments)
        var newTrigger: AutomationTriggerSpec?
        var days: [Int]? = arguments["days"] == nil || arguments["days"] is NSNull ? nil : try weekdays(arguments)
        if let raw = arguments["trigger"], !(raw is NSNull) {
            guard let triggerArguments = raw as? [String: Any] else {
                throw AutomationError.invalid(field: "trigger", reason: "expected an object with 'type'")
            }
            newTrigger = try trigger(triggerArguments, home: home)
            if days == nil, triggerArguments["days"] != nil, !(triggerArguments["days"] is NSNull) { days = try weekdays(triggerArguments) }
        }
        let condition = try self.condition(arguments, home: home)
        func list(_ key: String) throws -> [String] {
            guard let raw = arguments[key], !(raw is NSNull) else { return [] }
            guard let list = raw as? [String] else { throw AutomationError.invalid(field: key, reason: "expected a list of scene ids or names") }
            return list
        }
        let adding = try scenes(try list("add_scenes"), among: home.scenes.filter { $0.kind != .triggerOwned })
            .filter { scene in !automation.scenes.contains { $0.id == scene.id } }
        let removing = try scenes(try list("remove_scenes"), among: automation.scenes.filter { $0.kind != .triggerOwned })

        var oldDays: [Int] = [], oldConditions: String?, oldEvents: [AutomationEvent] = [], oldEndEvents: [AutomationEvent] = []
        let isEvent: Bool
        if case .event(let events, let endEvents, let conditions, let weekdays, _) = automation.kind {
            (oldDays, oldConditions, isEvent) = (weekdays.count == 7 ? [] : weekdays, conditions, true)
            (oldEvents, oldEndEvents) = (events, endEvents)
        } else {
            isEvent = false
        }
        if !isEvent, !recreate {
            let fields = [("trigger", newTrigger != nil), ("end_after_seconds", seconds != nil), ("days", days != nil), ("condition", condition != .absent)]
            for (field, given) in fields where given {
                throw AutomationError.invalid(field: field, reason: "only event automations can have this changed in place; '\(automation.name)' is a timer. Give a 'trigger' with recreate: true to replace it")
            }
        }
        if let newName, newName != automation.name,
           home.automations.contains(where: { $0.id != automation.id && same($0.name, newName) }) {
            throw AutomationError.nameTaken(name: newName)
        }

        let oldName = automation.name, oldSeconds = endDuration(automation)
        var result: [String: Any] = ["id": automation.id, "name": newName ?? oldName, "home": home.name]
        var changes: [String] = []
        var steps: [@MainActor () async throws -> Void] = []
        if let newName {
            result["previousName"] = oldName
            if newName != oldName {
                changes.append("rename '\(oldName)' -> '\(newName)'")
                steps.append { try await home.rename(automation, to: newName) }
            }
        }
        if let newTrigger {
            let old = triggerSummary(.event(events: oldEvents, endEvents: [], conditions: nil, weekdays: [], once: false))
            let new = triggerSummary(.event(events: [event(for: newTrigger, home: home)], endEvents: [], conditions: nil, weekdays: [], once: false))
            result["previousTrigger"] = isEvent ? old : triggerSummary(automation.kind)
            changes.append("trigger '\(isEvent ? old : triggerSummary(automation.kind))' -> '\(new)'")
            steps.append { try await home.setTrigger(newTrigger, for: automation) }
        }
        if let seconds {
            result["previousEndAfterSeconds"] = oldSeconds.map { $0 as Any } ?? NSNull()
            result["endAfterSeconds"] = seconds.map { $0 as Any } ?? NSNull()
            if seconds != oldSeconds {
                changes.append("end after \(oldSeconds.map { "\(Int($0))s" } ?? "none") -> \(seconds.map { "\(Int($0))s" } ?? "none")")
                steps.append { try await home.setEndDuration(seconds, for: automation) }
            }
        }
        if let days {
            let normal = days.count == 7 ? [] : days
            result["previousDays"] = oldDays.map { dayNames[$0 - 1] }
            result["days"] = normal.map { dayNames[$0 - 1] }
            if normal != oldDays {
                func show(_ days: [Int]) -> String { days.isEmpty ? "every day" : days.map { dayNames[$0 - 1] }.joined(separator: ",") }
                changes.append("days \(show(oldDays)) -> \(show(normal))")
                steps.append { try await home.setWeekdays(normal, for: automation) }
            }
        }
        if condition != .absent {
            var wanted: AutomationCondition?
            if case .set(let value) = condition { wanted = value }
            result["previousConditions"] = oldConditions.map { $0 as Any } ?? NSNull()
            result["condition"] = wanted.map { $0.text as Any } ?? NSNull()
            // The old conditions are only known as text, so a given condition is always applied.
            if wanted != nil || oldConditions != nil {
                changes.append("conditions \(oldConditions ?? "none") -> \(wanted?.text ?? "none")")
                steps.append { try await home.setCondition(wanted, for: automation) }
            }
        }
        if !adding.isEmpty {
            result["addedScenes"] = adding.map(\.name)
            changes.append("add scenes: \(adding.map(\.name).joined(separator: ", "))")
            for scene in adding { steps.append { try await home.addScene(scene, to: automation) } }
        }
        if !removing.isEmpty {
            result["removedScenes"] = removing.map(\.name)
            changes.append("remove scenes: \(removing.map(\.name).joined(separator: ", "))")
            for scene in removing { steps.append { try await home.removeScene(scene, from: automation) } }
        }
        let asked = newName != nil || newTrigger != nil || seconds != nil || days != nil || condition != .absent
            || arguments["add_scenes"] != nil || arguments["remove_scenes"] != nil || recreate
        guard asked else {
            throw AutomationError.invalid(field: "new_name", reason: "nothing to change: give new_name, trigger, end_after_seconds, days, condition, add_scenes, remove_scenes or recreate")
        }
        let replacement = Replacement()
        if recreate {
            // Everything the replacement needs, worked out before anything is touched.
            let trigger: AutomationTriggerSpec
            if let newTrigger {
                trigger = newTrigger
            } else if oldEvents.count == 1, let same = spec(for: oldEvents[0]) {
                trigger = same
            } else {
                throw AutomationError.invalid(field: "trigger", reason: "the existing trigger of '\(oldName)' cannot be copied (\(triggerSummary(automation.kind))); give 'trigger'")
            }
            var keptCondition: AutomationCondition?
            switch condition {
            case .set(let wanted): keptCondition = wanted
            case .remove: break
            case .absent:
                if let oldConditions {
                    throw AutomationError.invalid(field: "condition", reason: "HomeKit only hands back the existing conditions as text (\(oldConditions)), so they cannot be copied; give 'condition', or \"none\" to drop them")
                }
            }
            for end in oldEndEvents {
                if case .duration = end { continue }
                throw AutomationError.invalid(field: "recreate", reason: "'\(oldName)' ends on something other than a time (\(describe(end).text)), which cannot be copied")
            }
            let endAfter: Double? = seconds ?? oldSeconds
            let weekdays = days.map { $0.count == 7 ? [] : $0 } ?? oldDays
            let named = automation.scenes.filter { scene in scene.kind != .triggerOwned && !removing.contains { $0.id == scene.id } } + adding
            var copies: [(name: String, writes: [SceneWrite])] = []
            let finalName = newName ?? oldName
            for owned in automation.scenes where owned.kind == .triggerOwned && !owned.actions.isEmpty {
                var writes: [SceneWrite] = []
                for action in owned.actions {
                    guard case .write(let write) = action.content, write.targetValue != nil else {
                        throw AutomationError.invalid(field: "recreate", reason: "'\(oldName)' has an action of its own that is not a device value, so it cannot be copied into a scene")
                    }
                    writes.append(write)
                }
                var sceneName = finalName, suffix = 1
                while home.scenes.contains(where: { same($0.name, sceneName) }) || copies.contains(where: { same($0.name, sceneName) }) {
                    suffix += 1
                    sceneName = suffix == 2 ? "\(finalName) Actions" : "\(finalName) Actions \(suffix - 1)"
                }
                copies.append((sceneName, writes))
            }
            guard !named.isEmpty || !copies.isEmpty else {
                throw AutomationError.invalid(field: "recreate", reason: "'\(oldName)' would run nothing: HomeKit reports no scenes or actions for it; give 'add_scenes'")
            }
            for copy in copies {
                changes.append("copy its own \(copy.writes.count) action\(copy.writes.count == 1 ? "" : "s") into new scene '\(copy.name)'")
            }
            if !copies.isEmpty { result["createdScenes"] = copies.map(\.name) }
            changes.append("recreate: build a replacement, delete the original, then name and enable the replacement")
            let wasEnabled = automation.isEnabled
            steps = [{
                var made: [SceneModel] = []
                var built: AutomationModel?
                func undo() async {
                    if let built { try? await home.deleteAutomation(built) }
                    for scene in made { try? await home.deleteScene(scene) }
                }
                do {
                    var run = named
                    for copy in copies {
                        let scene = try await home.createScene(named: copy.name)
                        made.append(scene)
                        for write in copy.writes {
                            try await home.addWrite(of: write.targetValue as Any, to: write.characteristic, in: scene)
                        }
                        run.append(home.scenes.first { $0.id == scene.id } ?? scene)
                    }
                    built = try await home.createAutomation(AutomationSpec(
                        name: "\(finalName) (replacement)", trigger: trigger, weekdays: weekdays, scenes: run, enabled: false,
                        condition: keptCondition, endAfterSeconds: endAfter))
                    try await home.deleteAutomation(automation)
                } catch {
                    await undo()
                    throw error
                }
                guard let built else { return }
                replacement.id = built.id
                do {
                    try await home.rename(built, to: finalName)
                    if wasEnabled { try await home.setEnabled(true, for: built) }
                } catch {
                    throw AutomationError.recreatedPartly(name: "\(finalName) (replacement)", id: built.id, reason: error.localizedDescription)
                }
            }]
        }
        result["recreate"] = recreate
        result["changes"] = changes
        result["changed"] = !changes.isEmpty
        return UpdatePlan(home: home, id: automation.id, result: result, steps: steps, replacement: replacement)
    }

    static func delete(_ resolved: ResolvedAutomation) async throws -> [String: Any] {
        let summary = summary(resolved.automation)
        try await resolved.home.deleteAutomation(resolved.automation)
        return ["success": true, "deleted": summary, "home": resolved.home.name, "id": resolved.automation.id, "name": resolved.automation.name]
    }
}
