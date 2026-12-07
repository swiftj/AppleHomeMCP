import Foundation

// The slice of HomeKit that tool handlers need, as protocols, so handlers can be
// tested with fakes. Each protocol mirrors one HomeKit class; the adapters live
// in the app target. Ids are HomeKit's `uniqueIdentifier.uuidString`, and type
// UUIDs are `serviceType` / `characteristicType` as HomeKit reports them.

/// Mirrors `HMHome`.
protocol HomeModel {
    var id: String { get }
    var name: String { get }
    var isPrimary: Bool { get }
    /// `HMHome.rooms`. HomeKit leaves the default room (`roomForEntireHome`) out of this list.
    var rooms: [RoomModel] { get }
    var accessories: [AccessoryModel] { get }
}

/// Mirrors `HMRoom`.
protocol RoomModel {
    var id: String { get }
    var name: String { get }
}

/// Mirrors `HMAccessory`.
protocol AccessoryModel {
    var id: String { get }
    var name: String { get }
    var room: RoomModel? { get }
    var isReachable: Bool { get }
    var manufacturer: String? { get }
    var model: String? { get }
    var firmwareVersion: String? { get }
    var isBridged: Bool { get }
    var services: [ServiceModel] { get }
    /// Whether the accessory has a camera (`HMAccessory.cameraProfiles`). HomeKit does not
    /// hand third-party apps the camera stream service, so the services cannot tell.
    var hasCamera: Bool { get }
}

extension AccessoryModel {
    var hasCamera: Bool { false }
}

/// Mirrors `HMService`.
protocol ServiceModel {
    var id: String { get }
    var name: String { get }
    /// `HMService.serviceType`.
    var typeUUID: String { get }
    /// `HMService.isPrimaryService`.
    var isPrimary: Bool { get }
    var characteristics: [CharacteristicModel] { get }
}

/// Mirrors `HMCharacteristic`.
protocol CharacteristicModel {
    var id: String { get }
    /// `HMCharacteristic.characteristicType`.
    var typeUUID: String { get }
    /// The last value HomeKit saw; may be stale or nil. Use `read()` for a fresh one.
    var value: Any? { get }
    var properties: CharacteristicProperties { get }
    var metadata: CharacteristicMetadata? { get }

    /// Reads from the accessory and returns the new value (`readValue()` then `value`).
    func read() async throws -> Any?
    /// Writes to the accessory (`writeValue(_:)`).
    func write(_ value: Any?) async throws
}

/// From `HMCharacteristic.properties`, which is a list of `HMCharacteristicProperty…` strings.
struct CharacteristicProperties: Equatable {
    /// `HMCharacteristicPropertyReadable`
    var readable: Bool
    /// `HMCharacteristicPropertyWritable`
    var writable: Bool
    /// `HMCharacteristicPropertySupportsEventNotification`
    var notifying: Bool

    init(readable: Bool = false, writable: Bool = false, notifying: Bool = false) {
        self.readable = readable
        self.writable = writable
        self.notifying = notifying
    }
}

/// From `HMCharacteristicMetadata`. Every field is optional there too.
struct CharacteristicMetadata: Equatable {
    /// An `HMCharacteristicMetadataFormat…` string, e.g. "bool", "uint8", "float".
    var format: String?
    /// An `HMCharacteristicMetadataUnits…` string, e.g. "celsius", "percentage".
    var units: String?
    var minimum: Double?
    var maximum: Double?
    var step: Double?
    var validValues: [Int]?

    init(format: String? = nil, units: String? = nil, minimum: Double? = nil,
         maximum: Double? = nil, step: Double? = nil, validValues: [Int]? = nil) {
        self.format = format
        self.units = units
        self.minimum = minimum
        self.maximum = maximum
        self.step = step
        self.validValues = validValues
    }
}
