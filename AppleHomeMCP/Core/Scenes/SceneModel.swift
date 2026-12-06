import Foundation

// The slice of HomeKit's scene API that the scene tools need, as protocols, in the
// same style as Core/Addressing/HomeModel.swift. The adapters live in the app target.

/// From `HMActionSet.actionSetType`. The adapter maps HomeKit's `HMActionSetType…`
/// constants onto these cases; a type it does not recognise goes in `other`.
enum SceneKind: Equatable {
    /// `HMActionSetTypeUserDefined`
    case user
    /// `HMActionSetTypeWakeUp`
    case wakeUp
    /// `HMActionSetTypeSleep`
    case sleep
    /// `HMActionSetTypeHomeDeparture`
    case homeDeparture
    /// `HMActionSetTypeHomeArrival`
    case homeArrival
    /// `HMActionSetTypeTriggerOwned`: belongs to an automation, not shown as a scene.
    case triggerOwned
    case other(String)

    /// The four scenes HomeKit creates in every home. They cannot be deleted or renamed.
    var isBuiltIn: Bool {
        switch self {
        case .wakeUp, .sleep, .homeDeparture, .homeArrival: return true
        case .user, .triggerOwned, .other: return false
        }
    }

    /// Only user scenes can be deleted or renamed.
    var isUser: Bool { self == .user }

    var label: String {
        switch self {
        case .user: return "user"
        case .wakeUp: return "wake_up"
        case .sleep: return "sleep"
        case .homeDeparture: return "home_departure"
        case .homeArrival: return "home_arrival"
        case .triggerOwned: return "trigger_owned"
        case .other(let type): return type
        }
    }
}

/// What an `HMCharacteristicWriteAction` does.
struct SceneWrite {
    /// `HMCharacteristicWriteAction.characteristic`.
    let characteristic: CharacteristicModel
    /// `HMCharacteristic.service`. Nil only when HomeKit no longer knows it.
    let service: ServiceModel?
    /// `HMService.accessory`. Nil only when HomeKit no longer knows it.
    let accessory: AccessoryModel?
    /// `HMCharacteristicWriteAction.targetValue`.
    let targetValue: Any?

    init(characteristic: CharacteristicModel, service: ServiceModel?, accessory: AccessoryModel?, targetValue: Any?) {
        self.characteristic = characteristic
        self.service = service
        self.accessory = accessory
        self.targetValue = targetValue
    }
}

enum SceneActionContent {
    case write(SceneWrite)
    /// Any `HMAction` that is not a characteristic write (media playback, say).
    /// `description` says what it is as far as the adapter can tell, such as the class name.
    /// The adapter must return one of these for every such action: they are reported
    /// and never dropped.
    case opaque(description: String)
}

/// Mirrors `HMAction`.
protocol SceneActionModel {
    /// `HMAction.uniqueIdentifier.uuidString`.
    var id: String { get }
    var content: SceneActionContent { get }
}

extension SceneActionModel {
    var write: SceneWrite? {
        if case .write(let write) = content { return write }
        return nil
    }

    var isOpaque: Bool { write == nil }
}

/// Mirrors `HMActionSet`.
protocol SceneModel {
    /// `HMActionSet.uniqueIdentifier.uuidString`.
    var id: String { get }
    var name: String { get }
    var kind: SceneKind { get }
    /// `HMActionSet.actions`, every one of them, in any order.
    var actions: [SceneActionModel] { get }
    /// `HMActionSet.lastExecutionDate`.
    var lastExecuted: Date? { get }
}

/// An `HMHome` with its scenes and the operations that change them. Scenes and
/// actions passed in are ones this home handed out.
protocol SceneHomeModel: HomeModel {
    /// `HMHome.actionSets`.
    var scenes: [SceneModel] { get }

    /// `HMHome.executeActionSet(_:)`. HomeKit reports one error for the whole set.
    func execute(_ scene: SceneModel) async throws
    /// `HMHome.addActionSet(withName:)`.
    func createScene(named name: String) async throws -> SceneModel
    /// `HMHome.removeActionSet(_:)`.
    func deleteScene(_ scene: SceneModel) async throws
    /// `HMActionSet.updateName(_:)`.
    func rename(_ scene: SceneModel, to name: String) async throws
    /// `HMActionSet.addAction(_:)` with a new `HMCharacteristicWriteAction`.
    func addWrite(of value: Any, to characteristic: CharacteristicModel, in scene: SceneModel) async throws
    /// `HMCharacteristicWriteAction.updateTargetValue(_:)`.
    func updateTarget(of action: SceneActionModel, in scene: SceneModel, to value: Any) async throws
    /// `HMActionSet.removeAction(_:)`.
    func removeAction(_ action: SceneActionModel, from scene: SceneModel) async throws
}

/// A scene found by `SceneAccess.find`, with the home it belongs to.
struct ResolvedScene {
    let home: SceneHomeModel
    let scene: SceneModel
}

/// Which scene a tool call is about: `{"id": "<scene UUID>"}` or `{"name": "Movie Night", "home": "Beach House"}`.
struct SceneSelector: Equatable {
    enum Target: Equatable {
        case id(String)
        case name(String, home: String?)
    }

    var target: Target

    init(target: Target) {
        self.target = target
    }

    /// Reads `id`, `name` and `home`. `id` wins when both it and `name` are present.
    /// Missing, null and blank values count as absent.
    init(arguments: [String: Any]) throws {
        let id = try Self.string("id", in: arguments)
        let name = try Self.string("name", in: arguments)
        let home = try Self.string("home", in: arguments)
        if let id {
            target = .id(id)
        } else if let name {
            target = .name(name, home: home)
        } else {
            throw SceneError.missingScene
        }
    }

    private static func string(_ field: String, in arguments: [String: Any]) throws -> String? {
        guard let raw = arguments[field], !(raw is NSNull) else { return nil }
        guard let string = raw as? String else { throw SceneError.notAString(field: field) }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
