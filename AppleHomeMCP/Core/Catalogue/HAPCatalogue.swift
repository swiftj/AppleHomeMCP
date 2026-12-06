import Foundation

/// Lookups over the service and characteristic tables.
///
/// Every UUID argument accepts the full form in any case or the short hex form.
/// Names match case-insensitively. Unknown types return nil; the `...Name(for:)`
/// helpers fall back to the UUID so output always has something to show.
enum HAPCatalogue {
    /// Device type reported for a service the catalogue does not know.
    static let unknownDeviceType = "unknown"

    // MARK: Services

    static func service(uuid: String) -> HAPServiceEntry? {
        servicesByUUID[HAPUUID.normalize(uuid)]
    }

    static func service(named name: String) -> HAPServiceEntry? {
        servicesByName[name.lowercased()]
    }

    /// The catalogue name of a service, or its UUID when the catalogue does not know it.
    static func serviceName(for uuid: String) -> String {
        service(uuid: uuid)?.name ?? HAPUUID.normalize(uuid)
    }

    /// The listing type of a service, such as `light`, or `unknown`.
    static func deviceType(forServiceUUID uuid: String) -> String {
        service(uuid: uuid)?.deviceType ?? unknownDeviceType
    }

    // MARK: Characteristics

    static func characteristic(uuid: String) -> HAPCharacteristicEntry? {
        characteristicsByUUID[HAPUUID.normalize(uuid)]
    }

    static func characteristic(named name: String) -> HAPCharacteristicEntry? {
        characteristicsByName[name.lowercased()]
    }

    /// The catalogue name of a characteristic, or its UUID when the catalogue does not know it.
    static func characteristicName(for uuid: String) -> String {
        characteristic(uuid: uuid)?.name ?? HAPUUID.normalize(uuid)
    }

    // MARK: Enumerations

    /// Decodes a raw value, such as CurrentDoorState 3 to `closing`. Nil when the
    /// characteristic is unknown, is not an enumeration, or has no such value.
    static func enumLabel(characteristicUUID: String, rawValue: Int) -> String? {
        characteristic(uuid: characteristicUUID)?.label(for: rawValue)
    }

    /// Encodes a label back to its raw value, such as `closing` to 3.
    static func rawValue(characteristicUUID: String, label: String) -> Int? {
        characteristic(uuid: characteristicUUID)?.rawValue(forLabel: label)
    }

    // MARK: Write risk

    /// Services on which every write is `.secure`: locks, garage doors, doors and alarms.
    static let secureServiceUUIDs: Set<String> = Set(
        ["LockMechanism", "LockManagement", "GarageDoorOpener", "Door", "SecuritySystem"]
            .compactMap { servicesByName[$0.lowercased()]?.uuid }
    )

    /// The tier a write to this characteristic needs when it sits on this service.
    ///
    /// A characteristic that is secure by type stays secure on any service, including
    /// an unknown one. Anything on a secure service is secure, so TargetPosition is
    /// `.control` on a WindowCovering and `.secure` on a Door. Unknown characteristics
    /// elsewhere are `.control`.
    static func writeTier(serviceUUID: String?, characteristicUUID: String) -> RiskTier {
        let byCharacteristic = characteristic(uuid: characteristicUUID)?.writeTier ?? .control
        if let serviceUUID, secureServiceUUIDs.contains(HAPUUID.normalize(serviceUUID)) {
            return max(byCharacteristic, .secure)
        }
        return byCharacteristic
    }

    // MARK: Indexes

    private static let servicesByUUID: [String: HAPServiceEntry] =
        Dictionary(services.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })

    private static let servicesByName: [String: HAPServiceEntry] =
        Dictionary(
            services.flatMap { entry in ([entry.name] + entry.aliases).map { ($0.lowercased(), entry) } },
            uniquingKeysWith: { first, _ in first }
        )

    private static let characteristicsByUUID: [String: HAPCharacteristicEntry] =
        Dictionary(characteristics.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })

    private static let characteristicsByName: [String: HAPCharacteristicEntry] =
        Dictionary(
            characteristics.flatMap { entry in ([entry.name] + entry.aliases).map { ($0.lowercased(), entry) } },
            uniquingKeysWith: { first, _ in first }
        )
}
