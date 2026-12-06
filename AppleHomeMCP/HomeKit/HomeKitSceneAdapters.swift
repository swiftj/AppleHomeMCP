import Foundation
import HomeKit

// HomeKit's scenes (`HMActionSet`) presented through the protocols in Core/Scenes,
// in the same style as HomeKitAdapters.swift.

struct HKSceneAction: SceneActionModel {
    let action: HMAction

    var id: String { action.uniqueIdentifier.uuidString }

    var content: SceneActionContent {
        guard let write = action as? HMCharacteristicWriteAction<NSCopying> else {
            // Media playback and anything newer: reported, never interpreted or dropped.
            return .opaque(description: String(describing: type(of: action)))
        }
        let service = write.characteristic.service
        return .write(SceneWrite(
            characteristic: HKCharacteristic(characteristic: write.characteristic),
            service: service.map(HKService.init),
            accessory: service?.accessory.map(HKAccessory.init),
            targetValue: write.targetValue))
    }
}

struct HKScene: SceneModel {
    let actionSet: HMActionSet

    var id: String { actionSet.uniqueIdentifier.uuidString }
    var name: String { actionSet.name }
    var actions: [SceneActionModel] { actionSet.actions.map(HKSceneAction.init) }
    var lastExecuted: Date? { actionSet.lastExecutionDate }

    var kind: SceneKind {
        switch actionSet.actionSetType {
        case HMActionSetTypeUserDefined: return .user
        case HMActionSetTypeWakeUp: return .wakeUp
        case HMActionSetTypeSleep: return .sleep
        case HMActionSetTypeHomeDeparture: return .homeDeparture
        case HMActionSetTypeHomeArrival: return .homeArrival
        case HMActionSetTypeTriggerOwned: return .triggerOwned
        default: return .other(actionSet.actionSetType)
        }
    }
}

/// A scene or action that did not come from this home, or a value HomeKit cannot store.
struct SceneAdapterError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension HKHome: SceneHomeModel {
    var scenes: [SceneModel] { home.actionSets.map(HKScene.init) }

    private func actionSet(_ scene: SceneModel) throws -> HMActionSet {
        if let set = (scene as? HKScene)?.actionSet { return set }
        if let set = home.actionSets.first(where: { $0.uniqueIdentifier.uuidString == scene.id }) { return set }
        throw SceneAdapterError(message: "Scene '\(scene.name)' is no longer in the home")
    }

    private func hmAction(_ action: SceneActionModel, in set: HMActionSet) throws -> HMAction {
        if let found = set.actions.first(where: { $0.uniqueIdentifier.uuidString == action.id }) { return found }
        throw SceneAdapterError(message: "The action is no longer in scene '\(set.name)'")
    }

    private func copyable(_ value: Any) throws -> NSCopying {
        guard let copyable = value as AnyObject as? NSCopying else {
            throw SceneAdapterError(message: "The value \(value) cannot be stored in a scene")
        }
        return copyable
    }

    @MainActor
    func execute(_ scene: SceneModel) async throws {
        let set = try actionSet(scene)
        try await home.executeActionSet(set)
        HomeRecorder.shared.recordOwnSceneRun(set, in: home)
    }

    @MainActor
    func createScene(named name: String) async throws -> SceneModel {
        HKScene(actionSet: try await home.addActionSet(named: name))
    }

    @MainActor
    func deleteScene(_ scene: SceneModel) async throws {
        try await home.removeActionSet(try actionSet(scene))
    }

    @MainActor
    func rename(_ scene: SceneModel, to name: String) async throws {
        try await actionSet(scene).updateName(name)
    }

    @MainActor
    func addWrite(of value: Any, to characteristic: CharacteristicModel, in scene: SceneModel) async throws {
        guard let hmCharacteristic = (characteristic as? HKCharacteristic)?.characteristic else {
            throw SceneAdapterError(message: "The characteristic is not one HomeKit handed out")
        }
        let action = HMCharacteristicWriteAction<NSCopying>(characteristic: hmCharacteristic, targetValue: try copyable(value))
        try await actionSet(scene).addAction(action)
    }

    @MainActor
    func updateTarget(of action: SceneActionModel, in scene: SceneModel, to value: Any) async throws {
        guard let write = try hmAction(action, in: actionSet(scene)) as? HMCharacteristicWriteAction<NSCopying> else {
            throw SceneAdapterError(message: "The action is not a characteristic write")
        }
        try await write.updateTargetValue(try copyable(value))
    }

    @MainActor
    func removeAction(_ action: SceneActionModel, from scene: SceneModel) async throws {
        let set = try actionSet(scene)
        try await set.removeAction(try hmAction(action, in: set))
    }
}

extension HomeKitManager {
    /// The homes with their scenes, as they are right now.
    func sceneHomes() -> [SceneHomeModel] {
        homeManager.homes.map(HKHome.init)
    }
}
