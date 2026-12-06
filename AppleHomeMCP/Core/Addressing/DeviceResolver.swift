import Foundation

/// An accessory found by `DeviceResolver.resolve`, with where it lives.
struct ResolvedDevice {
    let home: HomeModel
    let accessory: AccessoryModel
    /// Set when the selector's `id` was a service id rather than an accessory id.
    let service: ServiceModel?

    var room: RoomModel? { accessory.room }

    var candidate: DeviceCandidate {
        DeviceCandidate(id: accessory.id, name: accessory.name, room: room?.name, home: home.name)
    }
}

/// Turns a `DeviceSelector` into an accessory, and an accessory into one service.
/// Names and ids are compared ignoring case and surrounding whitespace.
struct DeviceResolver {
    let homes: [HomeModel]

    init(homes: [HomeModel]) {
        self.homes = homes
    }

    // MARK: - Accessory

    func resolve(_ selector: DeviceSelector) throws -> ResolvedDevice {
        switch selector.target {
        case .id(let id):
            return try resolve(id: id)
        case .name(let name, let room, let home):
            return try resolve(name: name, room: room, home: home)
        }
    }

    private func resolve(id: String) throws -> ResolvedDevice {
        for home in homes {
            for accessory in home.accessories where same(accessory.id, id) {
                return ResolvedDevice(home: home, accessory: accessory, service: nil)
            }
        }
        for home in homes {
            for accessory in home.accessories {
                if let service = accessory.services.first(where: { same($0.id, id) }) {
                    return ResolvedDevice(home: home, accessory: accessory, service: service)
                }
            }
        }
        throw AddressingError.deviceNotFound(query: id)
    }

    private func resolve(name: String, room: String?, home: String?) throws -> ResolvedDevice {
        var searched = homes
        if let home {
            searched = homes.filter { same($0.name, home) }
            if searched.isEmpty {
                throw AddressingError.homeNotFound(home: home, available: homes.map(\.name))
            }
        }

        if let room {
            let roomNames = searched.flatMap(roomNames(in:))
            if !roomNames.contains(where: { same($0, room) }) {
                throw AddressingError.roomNotFound(room: room, available: roomNames)
            }
        }

        var matches: [ResolvedDevice] = []
        for home in searched {
            for accessory in home.accessories where same(accessory.name, name) {
                if let room, !same(accessory.room?.name ?? "", room) { continue }
                matches.append(ResolvedDevice(home: home, accessory: accessory, service: nil))
            }
        }

        switch matches.count {
        case 0:
            throw AddressingError.deviceNotFound(query: name)
        case 1:
            return matches[0]
        default:
            throw AddressingError.ambiguousDevice(name: name, candidates: matches.map(\.candidate))
        }
    }

    /// A home's rooms plus any room an accessory sits in, because `HMHome.rooms`
    /// leaves out the default room. In order, without duplicates.
    private func roomNames(in home: HomeModel) -> [String] {
        var names: [String] = []
        for name in home.rooms.map(\.name) + home.accessories.compactMap({ $0.room?.name })
        where !names.contains(where: { same($0, name) }) {
            names.append(name)
        }
        return names
    }

    // MARK: - Service

    /// Picks the service of `device` that a tool should act on.
    ///
    /// - Parameters:
    ///   - selector: The `service` argument: a service id or a service name. When nil
    ///     and `device` was itself resolved from a service id, that service is used.
    ///   - acceptableTypes: Service type UUIDs the caller can work with.
    ///
    /// With nothing naming a service, the choice is: the only acceptable service,
    /// else the one acceptable service marked primary, else an ambiguity error.
    func service(of device: ResolvedDevice,
                 matching selector: String? = nil,
                 acceptableTypes: Set<String>) throws -> ServiceModel {
        let accessory = device.accessory
        let types = Set(acceptableTypes.map(normalised))
        let acceptable = accessory.services.filter { types.contains(normalised($0.typeUUID)) }

        if let selector {
            if let byID = accessory.services.first(where: { same($0.id, selector) }) {
                return try checked(byID, in: acceptable)
            }
            let named = acceptable.filter { same($0.name, selector) }
            switch named.count {
            case 0:
                if acceptable.isEmpty { throw AddressingError.noControllableService }
                throw AddressingError.serviceNotFound(query: selector, available: acceptable.map(candidate))
            case 1:
                return named[0]
            default:
                throw AddressingError.ambiguousService(accessory: accessory.name, candidates: named.map(candidate))
            }
        }

        if let addressed = device.service {
            return try checked(addressed, in: acceptable)
        }

        switch acceptable.count {
        case 0:
            throw AddressingError.noControllableService
        case 1:
            return acceptable[0]
        default:
            let primary = acceptable.filter(\.isPrimary)
            if primary.count == 1 { return primary[0] }
            throw AddressingError.ambiguousService(accessory: accessory.name, candidates: acceptable.map(candidate))
        }
    }

    /// A service addressed by id must still be of an acceptable type.
    private func checked(_ service: ServiceModel, in acceptable: [ServiceModel]) throws -> ServiceModel {
        guard acceptable.contains(where: { same($0.id, service.id) }) else {
            throw AddressingError.noControllableService
        }
        return service
    }

    private func candidate(_ service: ServiceModel) -> ServiceCandidate {
        ServiceCandidate(id: service.id, name: service.name, typeUUID: service.typeUUID)
    }

    // MARK: - Matching

    private func normalised(_ string: String) -> String {
        string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func same(_ lhs: String, _ rhs: String) -> Bool {
        normalised(lhs) == normalised(rhs)
    }
}
