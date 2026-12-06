import Foundation
@testable import AppleHomeCore

// In-memory stand-ins for the scene protocols, built on the fakes in Addressing/Fakes.swift.

enum SceneFakeType {
    static let lock = "00000045-0000-1000-8000-0026BB765291"
    static let garage = "00000041-0000-1000-8000-0026BB765291"
    static let door = "00000081-0000-1000-8000-0026BB765291"
    static let lockTarget = "0000001E-0000-1000-8000-0026BB765291"
    static let doorTarget = "00000032-0000-1000-8000-0026BB765291"
    static let targetPosition = "0000007C-0000-1000-8000-0026BB765291"
    static let currentTemperature = "00000011-0000-1000-8000-0026BB765291"
}

struct FakeSceneAction: SceneActionModel {
    let id: String
    var content: SceneActionContent

    static func write(_ characteristic: FakeCharacteristic, to value: Any?, service: FakeService?,
                      accessory: FakeAccessory?, id: String = UUID().uuidString) -> FakeSceneAction {
        FakeSceneAction(id: id, content: .write(SceneWrite(characteristic: characteristic, service: service,
                                                           accessory: accessory, targetValue: value)))
    }

    static func opaque(_ description: String = "HMMediaPlaybackAction", id: String = UUID().uuidString) -> FakeSceneAction {
        FakeSceneAction(id: id, content: .opaque(description: description))
    }
}

final class FakeScene: SceneModel {
    let id: String
    var name: String
    var kind: SceneKind
    var actions: [SceneActionModel]
    var lastExecuted: Date?

    init(_ name: String, id: String = UUID().uuidString, kind: SceneKind = .user,
         actions: [FakeSceneAction] = [], lastExecuted: Date? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.actions = actions
        self.lastExecuted = lastExecuted
    }
}

final class FakeSceneHome: SceneHomeModel {
    struct Refused: Error, LocalizedError {
        var errorDescription: String? { "HomeKit said no" }
    }

    let id: String
    var name: String
    var isPrimary: Bool
    var rooms: [RoomModel]
    var accessories: [AccessoryModel]
    var scenes: [SceneModel]

    /// Every call to a mutating method, in order, such as "execute Movie" or "add Brightness=40 to Movie".
    private(set) var log: [String] = []
    /// Method names ("execute", "create", "delete", "rename", "add", "update", "remove") that throw.
    var failing: Set<String> = []
    /// Characteristic ids that `execute` leaves untouched, as a device that ignores the scene would.
    var ignoredCharacteristics: Set<String> = []

    init(_ name: String = "Home", id: String = UUID().uuidString, isPrimary: Bool = true,
         rooms: [FakeRoom] = [], accessories: [FakeAccessory] = [], scenes: [FakeScene] = []) {
        self.id = id
        self.name = name
        self.isPrimary = isPrimary
        self.rooms = rooms
        self.accessories = accessories
        self.scenes = scenes
    }

    var executions: [String] { log.filter { $0.hasPrefix("execute ") } }

    private func record(_ method: String, _ detail: String) throws {
        if failing.contains(method) { throw Refused() }
        log.append("\(method) \(detail)")
    }

    private func fake(_ scene: SceneModel) -> FakeScene { scene as! FakeScene }

    private func name(of characteristic: CharacteristicModel) -> String {
        HAPCatalogue.characteristicName(for: characteristic.typeUUID)
    }

    /// Applies each write to its fake characteristic, skipping unreachable accessories and
    /// ignored characteristics. With "execute" failing it still applies them, then throws,
    /// which is how HomeKit behaves when part of a scene fails.
    func execute(_ scene: SceneModel) async throws {
        log.append("execute \(scene.name)")
        for action in scene.actions {
            guard let write = action.write, write.accessory?.isReachable == true,
                  let characteristic = write.characteristic as? FakeCharacteristic,
                  !ignoredCharacteristics.contains(characteristic.id) else { continue }
            characteristic.value = write.targetValue
        }
        if failing.contains("execute") { throw Refused() }
    }

    func createScene(named name: String) async throws -> SceneModel {
        try record("create", name)
        let scene = FakeScene(name)
        scenes.append(scene)
        return scene
    }

    func deleteScene(_ scene: SceneModel) async throws {
        try record("delete", scene.name)
        scenes.removeAll { $0.id == scene.id }
    }

    func rename(_ scene: SceneModel, to name: String) async throws {
        try record("rename", "\(scene.name) to \(name)")
        fake(scene).name = name
    }

    func addWrite(of value: Any, to characteristic: CharacteristicModel, in scene: SceneModel) async throws {
        try record("add", "\(name(of: characteristic))=\(value) to \(scene.name)")
        var owner: (FakeService, FakeAccessory)?
        for accessory in accessories {
            for service in accessory.services where service.characteristics.contains(where: { $0.id == characteristic.id }) {
                owner = (service as! FakeService, accessory as! FakeAccessory)
            }
        }
        fake(scene).actions.append(FakeSceneAction.write(characteristic as! FakeCharacteristic, to: value,
                                                         service: owner?.0, accessory: owner?.1))
    }

    func updateTarget(of action: SceneActionModel, in scene: SceneModel, to value: Any) async throws {
        guard let write = action.write else { fatalError("updateTarget on an opaque action") }
        try record("update", "\(name(of: write.characteristic))=\(value) in \(scene.name)")
        let scene = fake(scene)
        let index = scene.actions.firstIndex { $0.id == action.id }!
        scene.actions[index] = FakeSceneAction(id: action.id, content: .write(SceneWrite(
            characteristic: write.characteristic, service: write.service, accessory: write.accessory, targetValue: value)))
    }

    func removeAction(_ action: SceneActionModel, from scene: SceneModel) async throws {
        try record("remove", "\(action.id) from \(scene.name)")
        fake(scene).actions.removeAll { $0.id == action.id }
    }
}
