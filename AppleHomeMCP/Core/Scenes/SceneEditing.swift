import Foundation

// Creating, updating and deleting scenes. Every edit is planned first: a plan
// resolves and validates the whole request against the model and changes nothing.
// Only a plan can be applied, and only the planning functions here can make one,
// so a request that fails validation never reaches HomeKit.

/// One validated "set this characteristic to this value" in a planned edit.
@MainActor
struct PlannedSceneWrite {
    /// Index in the request's action list.
    let index: Int
    let device: ResolvedDevice
    let located: LocatedCharacteristic
    /// The coerced value, as it will be stored in the scene.
    let value: Any
    /// The scene's existing action for this characteristic, when there is one.
    let existing: SceneActionModel?

    /// True when the scene already holds this exact target.
    var isUnchanged: Bool {
        guard let write = existing?.write else { return false }
        return CharacteristicValue.matches(write.targetValue, value)
    }

    var change: String {
        if existing == nil { return "add" }
        return isUnchanged ? "unchanged" : "change"
    }

    var dictionary: [String: Any] {
        var item: [String: Any] = [
            "change": change,
            "accessory": device.accessory.name,
            "accessoryId": device.accessory.id,
            "room": device.room?.name ?? NSNull(),
            "service": located.service.name,
            "serviceId": located.service.id,
            "characteristic": located.name,
            "target": CharacteristicValue.json(value, kind: located.kind)
        ]
        if let label = SceneAccess.label(for: value, entry: located.entry) { item["targetLabel"] = label }
        if let previous = existing?.write, !isUnchanged {
            item["previousTarget"] = CharacteristicValue.json(previous.targetValue, kind: located.kind)
        }
        return item
    }

    fileprivate init(index: Int, device: ResolvedDevice, located: LocatedCharacteristic, value: Any, existing: SceneActionModel?) {
        self.index = index
        self.device = device
        self.located = located
        self.value = value
        self.existing = existing
    }
}

/// A validated request for a new scene. Made by `SceneAccess.planCreate`.
@MainActor
struct SceneCreatePlan {
    let home: SceneHomeModel
    let name: String
    let writes: [PlannedSceneWrite]

    /// What applying the plan would do, for a dry run.
    var preview: [String: Any] {
        ["home": home.name, "name": name, "actions": writes.map { $0.dictionary }]
    }

    fileprivate init(home: SceneHomeModel, name: String, writes: [PlannedSceneWrite]) {
        self.home = home
        self.name = name
        self.writes = writes
    }
}

/// A validated change to an existing scene. Made by `SceneAccess.planUpdate`.
@MainActor
struct SceneUpdatePlan {
    let home: SceneHomeModel
    let scene: SceneModel
    /// Nil when the name stays.
    let newName: String?
    /// Actions to add or retarget. Entries the scene already matches are kept for the report and skipped.
    let writes: [PlannedSceneWrite]
    /// Write actions to remove. Never an opaque action.
    let removals: [SceneActionModel]

    /// What applying the plan would do, for a dry run.
    var preview: [String: Any] {
        var result: [String: Any] = [
            "home": home.name,
            "scene": scene.name,
            "sceneId": scene.id,
            "set": writes.map { $0.dictionary },
            "remove": removals.map { SceneAccess.entry(for: $0) },
            "opaqueActionsKept": scene.actions.filter(\.isOpaque).count
        ]
        if let newName { result["rename"] = newName }
        return result
    }

    fileprivate init(home: SceneHomeModel, scene: SceneModel, newName: String?,
                     writes: [PlannedSceneWrite], removals: [SceneActionModel]) {
        self.home = home
        self.scene = scene
        self.newName = newName
        self.writes = writes
        self.removals = removals
    }
}

extension SceneAccess {
    // MARK: - Planning

    /// Validates a new scene.
    ///
    /// - Parameters:
    ///   - actions: One dictionary per action: the device selector fields (`id`, or `name`
    ///     with optional `room`; optional `service`), `characteristic` and `value`.
    ///   - home: A home name or id. When nil: the only home, else the primary home.
    ///
    /// Addressing and value validation are the ones `write_characteristic` uses. Throws
    /// before anything exists when the name is blank or taken, an action cannot be
    /// resolved, its characteristic is not writable, its value is invalid, or it is a
    /// Secure write.
    static func planCreate(name: String, actions: [[String: Any]], home: String? = nil,
                           in homes: [SceneHomeModel]) throws -> SceneCreatePlan {
        let target = try home.map { try self.home($0, in: homes) } ?? defaultHome(in: homes)
        let name = try validName(name, in: target, except: nil)
        let writes = try planWrites(actions, list: "actions", home: target, scene: nil)
        return SceneCreatePlan(home: target, name: name, writes: writes)
    }

    /// Validates a change to a scene.
    ///
    /// - Parameters:
    ///   - rename: A new name, or nil to keep the current one.
    ///   - set: Actions to add, or to retarget when the scene already writes that
    ///     characteristic. Same shape as `planCreate`'s `actions`.
    ///   - remove: Actions to remove: either `{"actionId": "<id>"}` or the device selector
    ///     fields plus `characteristic`.
    ///
    /// Actions not named in `set` or `remove` are left alone, so opaque actions always
    /// survive; removing one is refused. Renaming a built-in scene is refused. A Secure
    /// write in `set` is refused, including a new target for one the scene already has;
    /// removing a Secure write is allowed.
    static func planUpdate(_ resolved: ResolvedScene, rename: String? = nil,
                           set: [[String: Any]] = [], remove: [[String: Any]] = []) throws -> SceneUpdatePlan {
        let scene = resolved.scene

        var newName: String?
        if let rename {
            let name = try validName(rename, in: resolved.home, except: scene)
            if name != scene.name {
                guard scene.kind.isUser else {
                    throw SceneError.protectedScene(name: scene.name, kind: scene.kind, operation: "renamed")
                }
                newName = name
            }
        }

        let writes = try planWrites(set, list: "set", home: resolved.home, scene: scene)
        let removals = try planRemovals(remove, home: resolved.home, scene: scene)

        for write in writes {
            if let existing = write.existing, removals.contains(where: { same($0.id, existing.id) }) {
                throw SceneError.conflictingEdit(characteristic: write.located.name, device: write.device.accessory.name)
            }
        }
        guard newName != nil || !removals.isEmpty || writes.contains(where: { !$0.isUnchanged }) else {
            throw SceneError.nothingToChange
        }
        return SceneUpdatePlan(home: resolved.home, scene: scene, newName: newName, writes: writes, removals: removals)
    }

    private static func defaultHome(in homes: [SceneHomeModel]) throws -> SceneHomeModel {
        if homes.count == 1 { return homes[0] }
        let primary = homes.filter(\.isPrimary)
        guard primary.count == 1 else { throw SceneError.homeRequired(available: homes.map(\.name)) }
        return primary[0]
    }

    private static func validName(_ raw: String, in home: SceneHomeModel, except scene: SceneModel?) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw SceneError.invalidName(reason: "it is empty") }
        let taken = home.scenes.contains { other in
            same(other.name, name) && !(scene.map { same($0.id, other.id) } ?? false)
        }
        guard !taken else { throw SceneError.nameTaken(name: name) }
        return name
    }

    private static func planWrites(_ specs: [[String: Any]], list: String, home: SceneHomeModel,
                                   scene: SceneModel?) throws -> [PlannedSceneWrite] {
        var planned: [PlannedSceneWrite] = []
        for (index, spec) in specs.enumerated() {
            let write = try planWrite(spec, list: list, index: index, home: home, scene: scene)
            if planned.contains(where: { same($0.located.characteristic.id, write.located.characteristic.id) }) {
                throw SceneError.duplicateAction(list: list, action: index, characteristic: write.located.name,
                                                 device: write.device.accessory.name)
            }
            planned.append(write)
        }
        return planned
    }

    private static func planWrite(_ spec: [String: Any], list: String, index: Int, home: SceneHomeModel,
                                  scene: SceneModel?) throws -> PlannedSceneWrite {
        let (device, located) = try locate(spec, list: list, index: index, home: home)
        let name = located.name

        // The rule `run` applies, applied before the scene can come to contain the write.
        guard located.writeTier < .secure else {
            throw SceneError.secureAction(action: index, characteristic: name, service: located.serviceName,
                                          device: device.accessory.name)
        }
        do {
            guard located.characteristic.properties.writable else {
                throw CharacteristicError.notWritable(name: name)
            }
            guard let kind = located.kind else {
                throw CharacteristicError.unsupportedFormat(name: name, format: "unknown")
            }
            let value = try CharacteristicValue.coerce(spec["value"], name: name, kind: kind,
                                                       metadata: located.characteristic.metadata, catalogue: located.entry)
            return PlannedSceneWrite(index: index, device: device, located: located, value: value,
                                     existing: action(for: located.characteristic, in: scene))
        } catch let error as CharacteristicError {
            throw SceneError.invalidAction(list: list, action: index, message: error.message, fields: error.fields)
        }
    }

    private static func planRemovals(_ specs: [[String: Any]], home: SceneHomeModel,
                                     scene: SceneModel) throws -> [SceneActionModel] {
        var removals: [SceneActionModel] = []
        for (index, spec) in specs.enumerated() {
            let action: SceneActionModel
            if let raw = spec["actionId"], !(raw is NSNull) {
                guard let id = raw as? String else {
                    throw SceneError.invalidAction(list: "remove", action: index, message: "'actionId' must be a string", fields: [:])
                }
                guard let found = scene.actions.first(where: { same($0.id, id) }) else {
                    throw SceneError.actionNotInScene(action: index, query: "action id \(id)")
                }
                action = found
            } else {
                let (device, located) = try locate(spec, list: "remove", index: index, home: home)
                guard let found = self.action(for: located.characteristic, in: scene) else {
                    throw SceneError.actionNotInScene(action: index, query: "\(located.name) on '\(device.accessory.name)'")
                }
                action = found
            }
            guard !action.isOpaque else { throw SceneError.opaqueRemoval(action: index, id: action.id) }
            if removals.contains(where: { same($0.id, action.id) }) {
                throw SceneError.duplicateAction(list: "remove", action: index,
                                                 characteristic: entry(for: action)["characteristic"] as? String ?? action.id,
                                                 device: action.write?.accessory?.name ?? "")
            }
            removals.append(action)
        }
        return removals
    }

    /// Resolves a spec's device and characteristic within one home, with the resolvers the write tools use.
    private static func locate(_ spec: [String: Any], list: String, index: Int,
                               home: SceneHomeModel) throws -> (ResolvedDevice, LocatedCharacteristic) {
        do {
            let selector = try DeviceSelector(arguments: spec)
            let device = try DeviceResolver(homes: [home]).resolve(selector)
            guard let query = (spec["characteristic"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !query.isEmpty else {
                throw SceneError.invalidAction(list: list, action: index, message: "Missing 'characteristic'", fields: [:])
            }
            return (device, try CharacteristicAccess.locate(query, on: device, service: selector.service))
        } catch let error as AddressingError {
            throw SceneError.invalidAction(list: list, action: index, message: error.message, fields: error.fields)
        } catch let error as CharacteristicError {
            throw SceneError.invalidAction(list: list, action: index, message: error.message, fields: error.fields)
        }
    }

    private static func action(for characteristic: CharacteristicModel, in scene: SceneModel?) -> SceneActionModel? {
        scene?.actions.first { action in
            action.write.map { same($0.characteristic.id, characteristic.id) } ?? false
        }
    }

    // MARK: - Applying

    /// Creates the planned scene and adds its actions. If HomeKit refuses an action,
    /// the half-built scene is deleted again and the error says whether that worked.
    static func create(_ plan: SceneCreatePlan) async throws -> [String: Any] {
        let scene: SceneModel
        do {
            scene = try await plan.home.createScene(named: plan.name)
        } catch {
            throw SceneError.applyFailed(step: "create the scene", reason: error.localizedDescription, fields: [:])
        }
        for write in plan.writes {
            do {
                try await plan.home.addWrite(of: write.value, to: write.located.characteristic, in: scene)
            } catch {
                let rolledBack = (try? await plan.home.deleteScene(scene)) != nil
                var fields: [String: Any] = ["action": write.index, "rolledBack": rolledBack]
                if !rolledBack { fields["sceneId"] = scene.id }
                throw SceneError.applyFailed(step: "add \(write.located.name) on '\(write.device.accessory.name)'",
                                             reason: error.localizedDescription, fields: fields)
            }
        }
        var result = summary(current(scene, in: plan.home))
        result["success"] = true
        result["home"] = plan.home.name
        result["actions"] = plan.writes.map { $0.dictionary }
        return result
    }

    /// Applies a planned update: rename, then retargets and additions, then removals.
    /// If HomeKit refuses a step, the error lists the steps already applied; they are not undone.
    static func update(_ plan: SceneUpdatePlan) async throws -> [String: Any] {
        let home = plan.home
        let scene = plan.scene
        var applied: [[String: Any]] = []

        func attempt(_ step: String, _ record: [String: Any], _ body: () async throws -> Void) async throws {
            do {
                try await body()
                applied.append(record)
            } catch {
                throw SceneError.applyFailed(step: step, reason: error.localizedDescription,
                                             fields: ["sceneId": scene.id, "applied": applied])
            }
        }

        if let newName = plan.newName {
            try await attempt("rename the scene", ["change": "rename", "from": scene.name, "to": newName]) {
                try await home.rename(scene, to: newName)
            }
        }
        var unchanged: [[String: Any]] = []
        for write in plan.writes {
            let label = "\(write.located.name) on '\(write.device.accessory.name)'"
            if write.isUnchanged {
                unchanged.append(write.dictionary)
            } else if let existing = write.existing {
                try await attempt("change \(label)", write.dictionary) {
                    try await home.updateTarget(of: existing, in: scene, to: write.value)
                }
            } else {
                try await attempt("add \(label)", write.dictionary) {
                    try await home.addWrite(of: write.value, to: write.located.characteristic, in: scene)
                }
            }
        }
        for action in plan.removals {
            var record = entry(for: action)
            record["change"] = "remove"
            try await attempt("remove \(record["characteristic"] ?? action.id) on '\(record["accessory"] ?? "")'", record) {
                try await home.removeAction(action, from: scene)
            }
        }

        let after = current(scene, in: home)
        var result = summary(after)
        result["success"] = true
        result["home"] = home.name
        result["applied"] = applied
        result["unchanged"] = unchanged
        result["opaqueActions"] = after.actions.filter(\.isOpaque).count
        return result
    }

    /// Deletes a user scene. Built-in scenes, and anything else that is not a user
    /// scene, are refused with that reason.
    static func delete(_ resolved: ResolvedScene) async throws -> [String: Any] {
        let scene = resolved.scene
        guard scene.kind.isUser else {
            throw SceneError.protectedScene(name: scene.name, kind: scene.kind, operation: "deleted")
        }
        // Taken before the delete, as a record of what the scene held.
        var result = summary(scene)
        result["actions"] = ordered(scene.actions).map { entry(for: $0) }
        do {
            try await resolved.home.deleteScene(scene)
        } catch {
            throw SceneError.applyFailed(step: "delete the scene", reason: error.localizedDescription,
                                         fields: ["sceneId": scene.id])
        }
        result["deleted"] = true
        result["home"] = resolved.home.name
        return result
    }

    /// The home's present copy of a scene, since an adapter's value may be a snapshot.
    private static func current(_ scene: SceneModel, in home: SceneHomeModel) -> SceneModel {
        home.scenes.first { same($0.id, scene.id) } ?? scene
    }
}
