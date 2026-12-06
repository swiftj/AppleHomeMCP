import Foundation

/// Lists, describes and runs scenes through the model protocols. Editing is in
/// `SceneEditing.swift`. Everything the scene tools do that can be tested without
/// HomeKit lives here.
///
/// A scene with any Secure write (lock, garage door, door, alarm) is a Secure scene.
/// `run` refuses those outright. Nothing in this type takes a parameter that changes that.
@MainActor
enum SceneAccess {
    /// Seconds `run` waits after executing before it reads the targets back.
    static var readBackDelay: TimeInterval = 2

    // MARK: - Listing

    /// Every home with its scenes: id, name, type, built-in or user, action count,
    /// last run time and risk tier. Scenes that belong to automations are left out.
    static func list(_ homes: [SceneHomeModel]) -> [[String: Any]] {
        homes.map { home in
            let scenes = home.scenes.filter { $0.kind != .triggerOwned }
            return [
                "home": home.name,
                "homeId": home.id,
                "scenes": scenes
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    .map(summary)
            ]
        }
    }

    /// The listing entry for one scene.
    static func summary(_ scene: SceneModel) -> [String: Any] {
        [
            "id": scene.id,
            "name": scene.name,
            "type": scene.kind.label,
            "builtIn": scene.kind.isBuiltIn,
            "actionCount": scene.actions.count,
            "lastRun": scene.lastExecuted.map(timestamp) ?? NSNull(),
            "riskTier": riskTier(of: scene).rawValue
        ]
    }

    // MARK: - Finding

    /// Finds a scene by id in any home, or by name, optionally within one home
    /// (given by name or id). Compared ignoring case and surrounding whitespace.
    static func find(_ selector: SceneSelector, in homes: [SceneHomeModel]) throws -> ResolvedScene {
        switch selector.target {
        case .id(let id):
            for home in homes {
                if let scene = home.scenes.first(where: { same($0.id, id) }) {
                    return ResolvedScene(home: home, scene: scene)
                }
            }
            throw SceneError.sceneNotFound(query: id, available: sceneNames(in: homes))

        case .name(let name, let homeQuery):
            var searched = homes
            if let homeQuery {
                searched = [try home(homeQuery, in: homes)]
            }
            var matches: [ResolvedScene] = []
            for home in searched {
                for scene in home.scenes where same(scene.name, name) {
                    matches.append(ResolvedScene(home: home, scene: scene))
                }
            }
            switch matches.count {
            case 0:
                throw SceneError.sceneNotFound(query: name, available: sceneNames(in: searched))
            case 1:
                return matches[0]
            default:
                throw SceneError.ambiguousScene(name: name, candidates: matches.map {
                    ["id": $0.scene.id, "name": $0.scene.name, "home": $0.home.name]
                })
            }
        }
    }

    /// A home by name or id.
    static func home(_ query: String, in homes: [SceneHomeModel]) throws -> SceneHomeModel {
        guard let home = homes.first(where: { same($0.name, query) || same($0.id, query) }) else {
            throw SceneError.homeNotFound(home: query, available: homes.map(\.name))
        }
        return home
    }

    private static func sceneNames(in homes: [SceneHomeModel]) -> [String] {
        homes.flatMap { $0.scenes.filter { $0.kind != .triggerOwned }.map(\.name) }
    }

    // MARK: - Risk

    /// The tier a write action needs, from its characteristic and the service that carries it.
    static func writeTier(of write: SceneWrite) -> RiskTier {
        HAPCatalogue.writeTier(serviceUUID: write.service?.typeUUID, characteristicUUID: write.characteristic.typeUUID)
    }

    /// Secure when any action writes a Secure characteristic, else Control.
    /// Opaque actions carry no characteristic and count as Control.
    static func riskTier(of scene: SceneModel) -> RiskTier {
        scene.actions.contains { action in
            action.write.map { writeTier(of: $0) >= .secure } ?? false
        } ? .secure : .control
    }

    /// The scene's Secure writes, described as in `describe` but without current values.
    static func secureActions(in scene: SceneModel) -> [[String: Any]] {
        ordered(scene.actions).compactMap { action in
            guard let write = action.write, writeTier(of: write) >= .secure else { return nil }
            return entry(for: action)
        }
    }

    // MARK: - Describing

    /// The diagnostic view of a scene: each action with its accessory, room, service,
    /// characteristic, target and current value, and flags for an unreachable accessory,
    /// a value already at target and a value that differs from the target.
    ///
    /// Current values are read fresh from reachable accessories; otherwise the cached
    /// value is given and marked `"cached": true`. Opaque actions are listed as such.
    static func describe(_ resolved: ResolvedScene) async -> [String: Any] {
        let scene = resolved.scene
        let actions = ordered(scene.actions)
        let readings = await readings(for: actions)

        var unreachable = 0, atTarget = 0, mismatch = 0, opaque = 0
        var entries: [[String: Any]] = []
        for (action, reading) in zip(actions, readings) {
            var item = entry(for: action)
            guard let write = action.write, let reading else {
                opaque += 1
                entries.append(item)
                continue
            }
            let (entry, kind) = catalogue(write)
            let reachable = write.accessory?.isReachable ?? false
            // A value HomeKit never saw cannot be compared.
            let known = reading.value != nil
            let matches = known && CharacteristicValue.matches(reading.value, write.targetValue)

            item["current"] = CharacteristicValue.json(reading.value, kind: kind)
            if let label = label(for: reading.value, entry: entry) { item["currentLabel"] = label }
            item["cached"] = reading.cached
            if let error = reading.error { item["readError"] = error }
            item["reachable"] = reachable
            item["unreachable"] = !reachable
            item["atTarget"] = matches
            item["mismatch"] = known && !matches
            entries.append(item)

            if !reachable { unreachable += 1 }
            if matches { atTarget += 1 } else if known { mismatch += 1 }
        }

        var result = summary(scene)
        result["home"] = resolved.home.name
        result["homeId"] = resolved.home.id
        result["actions"] = entries
        result["summary"] = [
            "actions": actions.count,
            "writes": actions.count - opaque,
            "opaque": opaque,
            "unreachable": unreachable,
            "atTarget": atTarget,
            "mismatch": mismatch
        ]
        return result
    }

    // MARK: - Running

    /// Executes a scene, waits `readBackDelay`, then re-reads every write action's
    /// characteristic and reports requested against read-back for each.
    ///
    /// A Secure scene is refused before anything is executed. An execution error from
    /// HomeKit, which covers the whole set, is returned as `executionError` next to the
    /// per-action results rather than thrown, so the read-back is never lost.
    static func run(_ resolved: ResolvedScene) async throws -> [String: Any] {
        let scene = resolved.scene
        guard riskTier(of: scene) < .secure else {
            throw SceneError.secureScene(name: scene.name, actions: secureActions(in: scene))
        }

        let actions = ordered(scene.actions)
        // What HomeKit believed before the run, to tell "changed" from "was already there".
        let before = actions.map { $0.write?.characteristic.value }

        var executionError: String?
        do {
            try await resolved.home.execute(scene)
        } catch {
            executionError = error.localizedDescription
        }

        if readBackDelay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(readBackDelay * 1_000_000_000))
        }
        let readings = await readings(for: actions)

        var tookEffect = 0, notApplied = 0, unverified = 0, unreachable = 0, opaque = 0
        var entries: [[String: Any]] = []
        for (index, action) in actions.enumerated() {
            var item = entry(for: action)
            guard let write = action.write, let reading = readings[index] else {
                opaque += 1
                item["tookEffect"] = NSNull()
                entries.append(item)
                continue
            }
            let (entry, kind) = catalogue(write)
            let reachable = write.accessory?.isReachable ?? false
            let previous = before[index]

            item.removeValue(forKey: "target")
            item.removeValue(forKey: "targetLabel")
            item["requested"] = CharacteristicValue.json(write.targetValue, kind: kind)
            if let label = label(for: write.targetValue, entry: entry) { item["requestedLabel"] = label }
            item["previous"] = CharacteristicValue.json(previous, kind: kind)
            item["alreadyAtTarget"] = previous != nil && CharacteristicValue.matches(previous, write.targetValue)
            item["unreachable"] = !reachable
            if !reachable { unreachable += 1 }

            if reading.cached {
                // No fresh read, so whether the action took effect is unknown.
                item["readBack"] = NSNull()
                item["verified"] = false
                item["tookEffect"] = NSNull()
                item["readError"] = reading.error ?? "Could not be read back"
                unverified += 1
            } else {
                let matches = CharacteristicValue.matches(reading.value, write.targetValue)
                item["readBack"] = CharacteristicValue.json(reading.value, kind: kind)
                if let label = label(for: reading.value, entry: entry) { item["readBackLabel"] = label }
                item["verified"] = true
                item["tookEffect"] = matches
                if matches { tookEffect += 1 } else { notApplied += 1 }
            }
            entries.append(item)
        }

        let writes = actions.count - opaque
        return [
            "scene": scene.name,
            "sceneId": scene.id,
            "home": resolved.home.name,
            "executed": executionError == nil,
            "executionError": executionError ?? NSNull(),
            "allTookEffect": executionError == nil && tookEffect == writes,
            "actions": entries,
            "summary": [
                "actions": actions.count,
                "writes": writes,
                "tookEffect": tookEffect,
                "notApplied": notApplied,
                "unverified": unverified,
                "unreachable": unreachable,
                "opaque": opaque
            ]
        ]
    }

    // MARK: - Action entries

    /// What is known about an action without reading anything: where it points and its target.
    static func entry(for action: SceneActionModel) -> [String: Any] {
        switch action.content {
        case .opaque(let description):
            return [
                "id": action.id,
                "type": "opaque",
                "description": description,
                "note": "Not a characteristic write. It runs with the scene but cannot be inspected, verified or edited here"
            ]
        case .write(let write):
            let (entry, kind) = catalogue(write)
            var item: [String: Any] = [
                "id": action.id,
                "type": "write",
                "accessory": write.accessory?.name ?? NSNull(),
                "accessoryId": write.accessory?.id ?? NSNull(),
                "room": write.accessory?.room?.name ?? NSNull(),
                "service": write.service?.name ?? NSNull(),
                "serviceId": write.service?.id ?? NSNull(),
                "serviceType": write.service.map { HAPCatalogue.serviceName(for: $0.typeUUID) } ?? NSNull(),
                "characteristic": HAPCatalogue.characteristicName(for: write.characteristic.typeUUID),
                "target": CharacteristicValue.json(write.targetValue, kind: kind),
                "writeTier": writeTier(of: write).rawValue
            ]
            if let label = label(for: write.targetValue, entry: entry) { item["targetLabel"] = label }
            return item
        }
    }

    /// Write actions by accessory, service and characteristic, then opaque actions.
    /// HomeKit keeps a scene's actions in a set, so this gives output a stable order.
    static func ordered(_ actions: [SceneActionModel]) -> [SceneActionModel] {
        func key(_ action: SceneActionModel) -> [String] {
            guard let write = action.write else { return ["1", "", "", "", action.id] }
            return ["0", write.accessory?.name.lowercased() ?? "", write.service?.name.lowercased() ?? "",
                    HAPCatalogue.characteristicName(for: write.characteristic.typeUUID), action.id]
        }
        return actions.sorted { key($0).lexicographicallyPrecedes(key($1)) }
    }

    private static func catalogue(_ write: SceneWrite) -> (HAPCharacteristicEntry?, CharacteristicValue.Kind?) {
        let entry = HAPCatalogue.characteristic(uuid: write.characteristic.typeUUID)
        return (entry, CharacteristicValue.kind(metadataFormat: write.characteristic.metadata?.format, catalogue: entry))
    }

    static func label(for value: Any?, entry: HAPCharacteristicEntry?) -> String? {
        guard let entry, entry.isEnum, let number = value as? NSNumber,
              let int = Int(exactly: number.doubleValue) else { return nil }
        return entry.label(for: int)
    }

    // MARK: - Reading

    private struct Reading {
        var value: Any?
        /// True when `value` is HomeKit's cached value rather than a fresh read.
        var cached: Bool
        var error: String?
    }

    /// One reading per action, in order and in parallel; nil for opaque actions.
    private static func readings(for actions: [SceneActionModel]) async -> [Reading?] {
        await withTaskGroup(of: (Int, Reading?).self) { group in
            for (index, action) in actions.enumerated() {
                group.addTask { @MainActor in
                    guard let write = action.write else { return (index, nil) }
                    return (index, await reading(of: write))
                }
            }
            var results = [Reading?](repeating: nil, count: actions.count)
            for await (index, reading) in group { results[index] = reading }
            return results
        }
    }

    private static func reading(of write: SceneWrite) async -> Reading {
        let characteristic = write.characteristic
        var reading = Reading(value: characteristic.value, cached: true, error: nil)
        guard let accessory = write.accessory else {
            reading.error = "The accessory is no longer in the home"
            return reading
        }
        guard accessory.isReachable else {
            reading.error = "Device not reachable"
            return reading
        }
        guard characteristic.properties.readable else {
            reading.error = "Not readable"
            return reading
        }
        do {
            let boxed = try await MCPTimeout.run(seconds: CharacteristicAccess.readTimeout) {
                ["value": try await characteristic.read() ?? NSNull()]
            }
            let value = boxed["value"]
            reading.value = value is NSNull ? nil : value
            reading.cached = false
        } catch is MCPTimeout.TimedOut {
            reading.error = "Timed out after \(MCPTimeout.describe(CharacteristicAccess.readTimeout)) seconds"
        } catch {
            reading.error = error.localizedDescription
        }
        return reading
    }

    // MARK: - Helpers

    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func same(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
