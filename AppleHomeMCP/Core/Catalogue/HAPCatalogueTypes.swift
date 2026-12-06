import Foundation

/// The value format a characteristic is expected to carry. HAP's integer widths
/// (uint8, uint16, uint32, uint64, int) all map to `int`.
enum HAPFormat: String, Codable, CaseIterable {
    case bool
    case int
    case float
    case string
    case data
    case tlv
}

/// The unit of a characteristic, where HAP fixes one.
enum HAPUnit: String, Codable, CaseIterable {
    case celsius
    case percentage
    case arcdegrees
    case lux
    case seconds
}

/// One HAP service type.
struct HAPServiceEntry: Equatable {
    /// Full upper-case UUID.
    let uuid: String
    /// Catalogue name, such as `Lightbulb` or `InputSource`.
    let name: String
    /// Other names that resolve to this entry in `HAPCatalogue.service(named:)`.
    let aliases: [String]
    /// Short type string for device listings, such as `light` or `garage_door`.
    let deviceType: String
    /// False for housekeeping services such as AccessoryInformation, which a user
    /// neither controls nor reads as a device.
    let isUserFacing: Bool

    var shortUUID: String { HAPUUID.short(uuid) ?? uuid }
}

/// One HAP characteristic type.
struct HAPCharacteristicEntry: Equatable {
    /// Full upper-case UUID.
    let uuid: String
    /// Catalogue name, such as `Brightness` or `TargetDoorState`.
    let name: String
    /// Other names that resolve to this entry in `HAPCatalogue.characteristic(named:)`.
    let aliases: [String]
    let format: HAPFormat
    let unit: HAPUnit?
    /// Whether HAP defines the characteristic as writable. A device can still differ;
    /// the characteristic's own properties decide at run time.
    let isWritable: Bool
    /// The tier a write needs, judged by the characteristic alone. Use
    /// `HAPCatalogue.writeTier(serviceUUID:characteristicUUID:)` for the tier that
    /// also takes the owning service into account.
    let writeTier: RiskTier
    /// Raw value to label, for enumerations. Empty when the value is not an enumeration.
    let enumLabels: [Int: String]

    var shortUUID: String { HAPUUID.short(uuid) ?? uuid }

    var isEnum: Bool { !enumLabels.isEmpty }

    /// The label for a raw value, or nil when the value is not one the catalogue knows.
    func label(for rawValue: Int) -> String? {
        enumLabels[rawValue]
    }

    /// The raw value for a label. Case, spaces and hyphens are ignored, so
    /// "Arrow Up", "arrow-up" and "arrow_up" all match.
    func rawValue(forLabel label: String) -> Int? {
        let wanted = HAPCharacteristicEntry.canonical(label)
        return enumLabels.first { $0.value == wanted }?.key
    }

    private static func canonical(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "-", with: "_")
    }
}
