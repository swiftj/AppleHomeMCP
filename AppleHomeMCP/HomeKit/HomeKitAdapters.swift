import Foundation
import HomeKit

// Thin wrappers that present HomeKit's classes through the HomeKit-free model
// protocols in Core/Addressing, so resolution and (later) tool logic can be
// unit-tested with fakes. Each wrapper keeps the HomeKit object it wraps.

struct HKHome: HomeModel {
    let home: HMHome

    var id: String { home.uniqueIdentifier.uuidString }
    var name: String { home.name }
    var isPrimary: Bool { home.isPrimary }
    var rooms: [RoomModel] { home.rooms.map(HKRoom.init) }
    var accessories: [AccessoryModel] { home.accessories.map(HKAccessory.init) }
}

struct HKRoom: RoomModel {
    let room: HMRoom

    var id: String { room.uniqueIdentifier.uuidString }
    var name: String { room.name }
}

struct HKAccessory: AccessoryModel {
    let accessory: HMAccessory

    var id: String { accessory.uniqueIdentifier.uuidString }
    var name: String { accessory.name }
    var room: RoomModel? { accessory.room.map(HKRoom.init) }
    var isReachable: Bool { accessory.isReachable }
    var manufacturer: String? { accessory.manufacturer }
    var model: String? { accessory.model }
    var firmwareVersion: String? { accessory.firmwareVersion }
    var isBridged: Bool { accessory.isBridged }
    var services: [ServiceModel] { accessory.services.map(HKService.init) }
    var hasCamera: Bool { !(accessory.cameraProfiles ?? []).isEmpty }
}

struct HKService: ServiceModel {
    let service: HMService

    var id: String { service.uniqueIdentifier.uuidString }
    var name: String { service.name }
    var typeUUID: String { service.serviceType }
    var isPrimary: Bool { service.isPrimaryService }
    var characteristics: [CharacteristicModel] { service.characteristics.map(HKCharacteristic.init) }
}

struct HKCharacteristic: CharacteristicModel {
    let characteristic: HMCharacteristic

    var id: String { characteristic.uniqueIdentifier.uuidString }
    var typeUUID: String { characteristic.characteristicType }
    var value: Any? { characteristic.value }

    var properties: CharacteristicProperties {
        let properties = characteristic.properties
        return CharacteristicProperties(
            readable: properties.contains(HMCharacteristicPropertyReadable),
            writable: properties.contains(HMCharacteristicPropertyWritable),
            notifying: properties.contains(HMCharacteristicPropertySupportsEventNotification)
        )
    }

    var metadata: CharacteristicMetadata? {
        guard let metadata = characteristic.metadata else { return nil }
        return CharacteristicMetadata(
            format: metadata.format,
            units: metadata.units,
            minimum: metadata.minimumValue?.doubleValue,
            maximum: metadata.maximumValue?.doubleValue,
            step: metadata.stepValue?.doubleValue,
            validValues: metadata.validValues?.map(\.intValue)
        )
    }

    @MainActor
    func read() async throws -> Any? {
        try await characteristic.readValue()
        return characteristic.value
    }

    @MainActor
    func write(_ value: Any?) async throws {
        try await characteristic.writeValue(value)
        HomeRecorder.shared.recordOwnWrite(characteristic, value: value)
    }
}

extension HomeKitManager {
    /// A resolver over the homes as they are right now.
    func deviceResolver() -> DeviceResolver {
        DeviceResolver(homes: homeManager.homes.map(HKHome.init))
    }
}
