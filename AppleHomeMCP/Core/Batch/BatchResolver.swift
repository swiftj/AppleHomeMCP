import Foundation

/// One service a batch acts on, with the accessory and home it belongs to.
struct BatchTarget {
    let home: HomeModel
    let accessory: AccessoryModel
    let service: ServiceModel

    /// The target as `CharacteristicAccess` wants it: addressed down to the service.
    var device: ResolvedDevice {
        ResolvedDevice(home: home, accessory: accessory, service: service)
    }

    /// True when any write to this service needs the Secure tier.
    var isSecure: Bool { BatchSafety.isSecure(service) }

    /// Who this is, for plans and results.
    var summary: [String: Any] {
        var dict: [String: Any] = [
            "id": accessory.id,
            "name": accessory.name,
            "home": home.name,
            "service": service.name,
            "serviceId": service.id,
            "type": HAPCatalogue.deviceType(forServiceUUID: service.typeUUID)
        ]
        if let room = accessory.room { dict["room"] = room.name }
        return dict
    }
}

/// The one place the batch core decides what is Secure.
enum BatchSafety {
    /// A service is Secure when the catalogue lists it as such (locks, garage doors,
    /// doors, security systems) or when any characteristic on it is Secure to write.
    static func isSecure(_ service: ServiceModel) -> Bool {
        if HAPCatalogue.secureServiceUUIDs.contains(HAPUUID.normalize(service.typeUUID)) { return true }
        return service.characteristics.contains {
            HAPCatalogue.writeTier(serviceUUID: service.typeUUID, characteristicUUID: $0.typeUUID) >= .secure
        }
    }
}

/// A device left out of a batch on purpose, with the reason.
struct BatchSkipped {
    enum Reason: String {
        /// Locks, garage doors, doors and security systems are never written by a batch.
        case secure
        /// The device matched a type filter but has no way to carry the action out.
        case unsupportedAction = "unsupported_action"
    }

    let target: BatchTarget
    let reason: Reason
    let message: String

    static func secure(_ target: BatchTarget) -> BatchSkipped {
        let kind = HAPCatalogue.serviceName(for: target.service.typeUUID)
        return BatchSkipped(target: target, reason: .secure,
                            message: "\(kind) is a Secure service (locks, garage doors, doors and alarms). Batches never write to these")
    }

    var dictionary: [String: Any] {
        var dict = target.summary
        dict["status"] = BatchDeviceResult.Status.skipped.rawValue
        dict["reason"] = reason.rawValue
        dict["message"] = message
        if reason == .secure { dict["riskTier"] = RiskTier.secure.rawValue }
        return dict
    }
}

/// Turns selections into services. Matching ignores case and surrounding whitespace.
struct BatchResolver {
    /// The names of the rooms in `zone` of `home`, or nil when that home has no such zone.
    typealias ZoneLookup = (_ zone: String, _ home: HomeModel) -> [String]?

    let homes: [HomeModel]
    /// The zone hook: nil until the model protocols describe zones.
    let zoneRooms: ZoneLookup?

    init(homes: [HomeModel], zoneRooms: ZoneLookup? = nil) {
        self.homes = homes
        self.zoneRooms = zoneRooms
    }

    // MARK: - Filters

    /// Every user-facing service the filter matches, Secure ones included: reading
    /// their state is fine. `BatchPlanner` is what keeps them out of writes.
    func targets(matching filter: BatchFilter) throws -> [BatchTarget] {
        var searched = homes
        if let home = filter.home {
            searched = homes.filter { same($0.name, home) || same($0.id, home) }
            if searched.isEmpty {
                throw AddressingError.homeNotFound(home: home, available: homes.map(\.name))
            }
        }

        if let room = filter.room {
            let names = searched.flatMap(roomNames(in:))
            if !names.contains(where: { same($0, room) }) {
                throw AddressingError.roomNotFound(room: room, available: names)
            }
        }

        var zoneRoomsByHome: [String: [String]] = [:]
        if let zone = filter.zone {
            guard let zoneRooms else { throw BatchError.zonesNotSupported }
            for home in searched {
                if let rooms = zoneRooms(zone, home) { zoneRoomsByHome[home.id] = rooms }
            }
            if zoneRoomsByHome.isEmpty { throw BatchError.zoneNotFound(zone: zone) }
        }

        let matchesType = try typeMatcher(filter.type)

        var targets: [BatchTarget] = []
        for home in searched {
            if filter.zone != nil, zoneRoomsByHome[home.id] == nil { continue }
            for accessory in home.accessories {
                let roomName = accessory.room?.name
                if let room = filter.room, !same(roomName ?? "", room) { continue }
                if let rooms = zoneRoomsByHome[home.id] {
                    guard let roomName, rooms.contains(where: { same($0, roomName) }) else { continue }
                }
                for service in accessory.services where Self.isUserFacing(service) && matchesType(service) {
                    targets.append(BatchTarget(home: home, accessory: accessory, service: service))
                }
            }
        }
        return targets
    }

    private func typeMatcher(_ type: String?) throws -> (ServiceModel) -> Bool {
        guard let type else { return { _ in true } }
        let deviceTypes = Set(HAPCatalogue.services.filter(\.isUserFacing).map(\.deviceType))
        var wanted = normalised(type).replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
        if !deviceTypes.contains(wanted), HAPCatalogue.service(named: wanted) == nil,
           wanted.hasSuffix("s"), deviceTypes.contains(String(wanted.dropLast())) {
            wanted = String(wanted.dropLast())   // "lights" for "light"
        }
        let namedUUID = HAPCatalogue.service(named: wanted)?.uuid
        guard deviceTypes.contains(wanted) || namedUUID != nil else {
            throw BatchError.unknownType(type: type, available: deviceTypes.sorted())
        }
        return { service in
            HAPCatalogue.deviceType(forServiceUUID: service.typeUUID) == wanted
                || HAPUUID.normalize(service.typeUUID).uppercased() == namedUUID
        }
    }

    // MARK: - Explicit devices

    /// The accessory a selector names, and the services of it the selector is about:
    /// the service named by `service`, else the service the id addressed, else every
    /// user-facing service.
    func explicit(_ selector: DeviceSelector) throws -> (device: ResolvedDevice, services: [ServiceModel]) {
        let device = try DeviceResolver(homes: homes).resolve(selector)
        let all = device.accessory.services
        if let wanted = selector.service {
            let named = all.filter {
                same($0.id, wanted) || same($0.name, wanted) || same(HAPCatalogue.serviceName(for: $0.typeUUID), wanted)
            }
            if named.isEmpty {
                throw AddressingError.serviceNotFound(
                    query: wanted,
                    available: all.filter(Self.isUserFacing).map { ServiceCandidate(id: $0.id, name: $0.name, typeUUID: $0.typeUUID) })
            }
            return (device, named)
        }
        if let addressed = device.service { return (device, [addressed]) }
        return (device, all.filter(Self.isUserFacing))
    }

    // MARK: - Matching

    /// Housekeeping services (AccessoryInformation and the like) are never batch targets.
    /// A service the catalogue does not know counts as user-facing.
    static func isUserFacing(_ service: ServiceModel) -> Bool {
        HAPCatalogue.service(uuid: service.typeUUID)?.isUserFacing ?? true
    }

    private func roomNames(in home: HomeModel) -> [String] {
        var names: [String] = []
        for name in home.rooms.map(\.name) + home.accessories.compactMap({ $0.room?.name })
        where !names.contains(where: { same($0, name) }) {
            names.append(name)
        }
        return names
    }

    private func normalised(_ string: String) -> String {
        string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func same(_ lhs: String, _ rhs: String) -> Bool {
        normalised(lhs) == normalised(rhs)
    }
}
