import Foundation

/// Which accessories `list_devices` returns. Every field narrows the match.
struct DeviceFilter: Equatable {
    var room: String?
    var home: String?
    /// A device type (`lock`, `light`, `window_covering`) or a service name (`Lightbulb`).
    var type: String?
    var reachable: Bool?
    var lowBattery: Bool?

    init(room: String? = nil, home: String? = nil, type: String? = nil, reachable: Bool? = nil, lowBattery: Bool? = nil) {
        self.room = room
        self.home = home
        self.type = type
        self.reachable = reachable
        self.lowBattery = lowBattery
    }

    /// Reads `room`, `home`, `type`, `reachable` and `low_battery`. Missing, null and blank mean absent.
    init(arguments: [String: Any]) throws {
        func string(_ key: String) throws -> String? {
            guard let raw = arguments[key], !(raw is NSNull) else { return nil }
            guard let text = raw as? String else { throw DeviceError.invalidArgument("'\(key)' must be a string") }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        func bool(_ key: String) throws -> Bool? {
            guard let raw = arguments[key], !(raw is NSNull) else { return nil }
            guard let number = raw as? NSNumber, MCPJSON.isBoolean(number) else {
                throw DeviceError.invalidArgument("'\(key)' must be true or false")
            }
            return number.boolValue
        }
        self.init(room: try string("room"), home: try string("home"), type: try string("type"),
                  reachable: try bool("reachable"), lowBattery: try bool("low_battery"))
    }
}

/// Why a single-device call failed. `attempted` says whether the device was asked.
enum DeviceError: Error, LocalizedError {
    case invalidArgument(String)
    case failed(message: String, fields: [String: Any], attempted: Bool)

    var message: String {
        switch self {
        case .invalidArgument(let reason): return reason
        case .failed(let message, _, _): return message
        }
    }

    var fields: [String: Any] {
        if case .failed(_, let fields, _) = self { return fields }
        return [:]
    }

    var attempted: Bool {
        if case .failed(_, _, let attempted) = self { return attempted }
        return false
    }

    var errorDescription: String? { message }
}

/// What `list_devices` says about each accessory: its type from the catalogue, every
/// user-facing service with the actions it accepts, and its battery.
@MainActor
enum DeviceListing {
    /// When an accessory has several kinds of service, the first of these it has names it:
    /// a TV with an art-mode switch is a TV, a lock with a battery is a lock.
    nonisolated static let typePrecedence = [
        "tv", "lock", "garage_door", "security_system", "thermostat", "heater_cooler", "humidifier_dehumidifier",
        "air_purifier", "doorbell", "camera", "door", "window", "window_covering", "irrigation_system", "faucet",
        "valve", "fan", "light", "outlet", "switch", "smart_speaker", "speaker", "sensor", "button"
    ]

    /// The accessory's device type, or `unknown` when it has no standard service.
    static func type(of accessory: AccessoryModel) -> String {
        var types = Set(accessory.services.map { HAPCatalogue.deviceType(forServiceUUID: $0.typeUUID) })
        if accessory.hasCamera { types.insert("camera") }
        return typePrecedence.first(where: types.contains) ?? HAPCatalogue.unknownDeviceType
    }

    /// The services worth listing: user-facing and known to the catalogue.
    static func services(of accessory: AccessoryModel) -> [ServiceModel] {
        accessory.services.filter { HAPCatalogue.service(uuid: $0.typeUUID)?.isUserFacing == true }
    }

    private static func value(_ name: String, of accessory: AccessoryModel) -> Any? {
        guard let uuid = HAPCatalogue.characteristic(named: name)?.uuid else { return nil }
        for service in accessory.services {
            if let found = service.characteristics.first(where: { HAPUUID.normalize($0.typeUUID).uppercased() == uuid }),
               let value = found.value {
                return value
            }
        }
        return nil
    }

    /// Battery level, low flag and charging state from the values HomeKit has cached,
    /// or nil for a device that reports none of them.
    static func battery(of accessory: AccessoryModel) -> [String: Any]? {
        var result: [String: Any] = [:]
        if let level = value("BatteryLevel", of: accessory) as? NSNumber { result["level"] = level.intValue }
        if let low = value("StatusLowBattery", of: accessory) as? NSNumber { result["low"] = low.intValue != 0 }
        if let charging = value("ChargingState", of: accessory) as? NSNumber {
            result["charging"] = HAPCatalogue.characteristic(named: "ChargingState")?.label(for: charging.intValue)
                ?? String(charging.intValue)
        }
        return result.isEmpty ? nil : result
    }

    static func summary(_ accessory: AccessoryModel, home: HomeModel) -> [String: Any] {
        var result: [String: Any] = [
            "id": accessory.id,
            "name": accessory.name,
            "room": accessory.room?.name ?? NSNull(),
            "home": home.name,
            "type": type(of: accessory),
            "reachable": accessory.isReachable,
            "manufacturer": accessory.manufacturer ?? NSNull(),
            "model": accessory.model ?? NSNull(),
            "services": services(of: accessory).map { service -> [String: Any] in
                [
                    "id": service.id,
                    "name": service.name,
                    "type": HAPCatalogue.deviceType(forServiceUUID: service.typeUUID),
                    "primary": service.isPrimary,
                    "actions": BatchActionTable.available(on: service)
                ]
            }
        ]
        if let battery = battery(of: accessory) { result["battery"] = battery }
        if accessory.hasCamera { result["camera"] = true }
        return result
    }

    /// Every accessory the filter matches, in home order.
    static func list(_ homes: [HomeModel], filter: DeviceFilter = DeviceFilter()) throws -> [[String: Any]] {
        func same(_ lhs: String, _ rhs: String) -> Bool {
            lhs.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }

        var searched = homes
        if let home = filter.home {
            searched = homes.filter { same($0.name, home) || same($0.id, home) }
            if searched.isEmpty { throw AddressingError.homeNotFound(home: home, available: homes.map(\.name)) }
        }
        if let room = filter.room {
            let names = searched.flatMap { $0.rooms.map(\.name) + $0.accessories.compactMap { $0.room?.name } }
            if !names.contains(where: { same($0, room) }) {
                throw AddressingError.roomNotFound(room: room, available: Array(Set(names)).sorted())
            }
        }

        var wantedType: String?
        var wantedService: String?
        if let type = filter.type {
            var wanted = type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
            let known = Set(HAPCatalogue.services.map(\.deviceType)).union([HAPCatalogue.unknownDeviceType])
            if !known.contains(wanted), HAPCatalogue.service(named: wanted) == nil,
               wanted.hasSuffix("s"), known.contains(String(wanted.dropLast())) {
                wanted = String(wanted.dropLast())   // "locks" for "lock"
            }
            wantedService = HAPCatalogue.service(named: wanted)?.uuid
            guard known.contains(wanted) || wantedService != nil else {
                throw BatchError.unknownType(type: type, available: typePrecedence)
            }
            wantedType = wanted
        }

        var result: [[String: Any]] = []
        for home in searched {
            for accessory in home.accessories {
                if let room = filter.room, !same(accessory.room?.name ?? "", room) { continue }
                if let reachable = filter.reachable, accessory.isReachable != reachable { continue }
                if let low = filter.lowBattery, (battery(of: accessory)?["low"] as? Bool ?? false) != low { continue }
                if let wantedType {
                    let matches = type(of: accessory) == wantedType || (wantedType == "camera" && accessory.hasCamera) || accessory.services.contains {
                        HAPCatalogue.deviceType(forServiceUUID: $0.typeUUID) == wantedType
                            || HAPUUID.normalize($0.typeUUID).uppercased() == wantedService
                    }
                    if !matches { continue }
                }
                result.append(summary(accessory, home: home))
            }
        }
        return result
    }
}
