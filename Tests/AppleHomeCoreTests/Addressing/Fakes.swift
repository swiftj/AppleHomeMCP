import Foundation
@testable import AppleHomeCore

// In-memory stand-ins for the HomeKit model protocols. Ids default to fresh UUIDs,
// so a home can be built in a line or two:
//
//     let office = FakeRoom("Office")
//     let lamp = FakeAccessory("Lamp", room: office, services: [.lightbulb()])
//     let home = FakeHome("Home", rooms: [office], accessories: [lamp])

/// Type UUIDs used by the tests, as HomeKit spells them.
enum FakeType {
    static let lightbulb = "00000043-0000-1000-8000-0026BB765291"
    static let fan = "00000040-0000-1000-8000-0026BB765291"
    static let switchService = "00000049-0000-1000-8000-0026BB765291"
    static let accessoryInformation = "0000003E-0000-1000-8000-0026BB765291"
    static let powerState = "00000025-0000-1000-8000-0026BB765291"
    static let brightness = "00000008-0000-1000-8000-0026BB765291"
}

final class FakeHome: HomeModel {
    let id: String
    var name: String
    var isPrimary: Bool
    var rooms: [RoomModel]
    var accessories: [AccessoryModel]

    init(_ name: String = "Home", id: String = UUID().uuidString, isPrimary: Bool = true,
         rooms: [FakeRoom] = [], accessories: [FakeAccessory] = []) {
        self.id = id
        self.name = name
        self.isPrimary = isPrimary
        self.rooms = rooms
        self.accessories = accessories
    }
}

final class FakeRoom: RoomModel {
    let id: String
    var name: String

    init(_ name: String, id: String = UUID().uuidString) {
        self.id = id
        self.name = name
    }
}

final class FakeAccessory: AccessoryModel {
    let id: String
    var name: String
    var room: RoomModel?
    var isReachable: Bool
    var manufacturer: String?
    var model: String?
    var firmwareVersion: String?
    var isBridged: Bool
    var services: [ServiceModel]
    var hasCamera = false

    init(_ name: String, id: String = UUID().uuidString, room: FakeRoom? = nil,
         isReachable: Bool = true, manufacturer: String? = "Acme", model: String? = "A1",
         firmwareVersion: String? = "1.0", isBridged: Bool = false, services: [FakeService] = []) {
        self.id = id
        self.name = name
        self.room = room
        self.isReachable = isReachable
        self.manufacturer = manufacturer
        self.model = model
        self.firmwareVersion = firmwareVersion
        self.isBridged = isBridged
        self.services = services
    }
}

final class FakeService: ServiceModel {
    let id: String
    var name: String
    var typeUUID: String
    var isPrimary: Bool
    var characteristics: [CharacteristicModel]

    init(_ name: String, type: String, id: String = UUID().uuidString, isPrimary: Bool = false,
         characteristics: [FakeCharacteristic] = []) {
        self.id = id
        self.name = name
        self.typeUUID = type
        self.isPrimary = isPrimary
        self.characteristics = characteristics
    }

    static func lightbulb(_ name: String = "Light", isPrimary: Bool = false) -> FakeService {
        FakeService(name, type: FakeType.lightbulb, isPrimary: isPrimary,
                    characteristics: [.power(), FakeCharacteristic(FakeType.brightness, value: 100)])
    }

    static func fan(_ name: String = "Fan", isPrimary: Bool = false) -> FakeService {
        FakeService(name, type: FakeType.fan, isPrimary: isPrimary, characteristics: [.power()])
    }

    static func info() -> FakeService {
        FakeService("Accessory Information", type: FakeType.accessoryInformation)
    }
}

final class FakeCharacteristic: CharacteristicModel {
    let id: String
    var typeUUID: String
    var value: Any?
    var properties: CharacteristicProperties
    var metadata: CharacteristicMetadata?

    /// What `read()` returns next; when nil, `read()` returns the current `value`.
    var freshValue: Any?
    /// Thrown by `read()` and `write(_:)` when set.
    var error: Error?
    /// Every value passed to `write(_:)`, in order.
    private(set) var writes: [Any?] = []

    init(_ type: String, id: String = UUID().uuidString, value: Any? = nil,
         properties: CharacteristicProperties = .init(readable: true, writable: true, notifying: true),
         metadata: CharacteristicMetadata? = nil) {
        self.id = id
        self.typeUUID = type
        self.value = value
        self.properties = properties
        self.metadata = metadata
    }

    static func power(_ on: Bool = false) -> FakeCharacteristic {
        FakeCharacteristic(FakeType.powerState, value: on, metadata: .init(format: "bool"))
    }

    func read() async throws -> Any? {
        if let error { throw error }
        if let freshValue { value = freshValue }
        return value
    }

    func write(_ value: Any?) async throws {
        if let error { throw error }
        writes.append(value)
        self.value = value
    }
}
