import Foundation
import HomeKit

// HomeKit's zones, service groups and the calls that rename and reorganise a home,
// presented through the protocols in Core/Housekeeping.

struct HKZone: ZoneModel {
    let zone: HMZone

    var id: String { zone.uniqueIdentifier.uuidString }
    var name: String { zone.name }
    var rooms: [RoomModel] { zone.rooms.map(HKRoom.init) }
}

struct HKServiceGroup: ServiceGroupModel {
    let group: HMServiceGroup

    var id: String { group.uniqueIdentifier.uuidString }
    var name: String { group.name }
    var services: [ServiceModel] { group.services.map(HKService.init) }
}

/// Something that did not come from this home.
struct HousekeepingAdapterError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension HKHome: HousekeepingHomeModel {
    var defaultRoom: RoomModel { HKRoom(room: home.roomForEntireHome()) }
    var zones: [ZoneModel] { home.zones.map(HKZone.init) }
    var groups: [ServiceGroupModel] { home.serviceGroups.map(HKServiceGroup.init) }

    private func gone(_ kind: String, _ name: String) -> HousekeepingAdapterError {
        HousekeepingAdapterError(message: "\(kind) '\(name)' is no longer in the home")
    }

    private func hm(_ accessory: AccessoryModel) throws -> HMAccessory {
        guard let found = home.accessories.first(where: { $0.uniqueIdentifier.uuidString == accessory.id }) else { throw gone("Accessory", accessory.name) }
        return found
    }

    private func hm(_ service: ServiceModel) throws -> HMService {
        for accessory in home.accessories {
            if let found = accessory.services.first(where: { $0.uniqueIdentifier.uuidString == service.id }) { return found }
        }
        throw gone("Service", service.name)
    }

    private func hm(_ room: RoomModel) throws -> HMRoom {
        let entire = home.roomForEntireHome()
        if entire.uniqueIdentifier.uuidString == room.id { return entire }
        guard let found = home.rooms.first(where: { $0.uniqueIdentifier.uuidString == room.id }) else { throw gone("Room", room.name) }
        return found
    }

    private func hm(_ zone: ZoneModel) throws -> HMZone {
        guard let found = home.zones.first(where: { $0.uniqueIdentifier.uuidString == zone.id }) else { throw gone("Zone", zone.name) }
        return found
    }

    private func hm(_ group: ServiceGroupModel) throws -> HMServiceGroup {
        guard let found = home.serviceGroups.first(where: { $0.uniqueIdentifier.uuidString == group.id }) else { throw gone("Group", group.name) }
        return found
    }

    @MainActor func rename(accessory: AccessoryModel, to name: String) async throws { try await hm(accessory).updateName(name) }
    @MainActor func rename(service: ServiceModel, to name: String) async throws { try await hm(service).updateName(name) }
    @MainActor func move(_ accessory: AccessoryModel, to room: RoomModel) async throws { try await home.assignAccessory(try hm(accessory), to: try hm(room)) }

    @MainActor func addRoom(named name: String) async throws -> RoomModel { HKRoom(room: try await home.addRoom(named: name)) }
    @MainActor func rename(room: RoomModel, to name: String) async throws { try await hm(room).updateName(name) }
    @MainActor func remove(room: RoomModel) async throws { try await home.removeRoom(try hm(room)) }

    @MainActor func addZone(named name: String) async throws -> ZoneModel { HKZone(zone: try await home.addZone(named: name)) }
    @MainActor func rename(zone: ZoneModel, to name: String) async throws { try await hm(zone).updateName(name) }
    @MainActor func remove(zone: ZoneModel) async throws { try await home.removeZone(try hm(zone)) }
    @MainActor func add(room: RoomModel, to zone: ZoneModel) async throws { try await hm(zone).addRoom(try hm(room)) }
    @MainActor func remove(room: RoomModel, from zone: ZoneModel) async throws { try await hm(zone).removeRoom(try hm(room)) }

    @MainActor func addGroup(named name: String) async throws -> ServiceGroupModel { HKServiceGroup(group: try await home.addServiceGroup(named: name)) }
    @MainActor func rename(group: ServiceGroupModel, to name: String) async throws { try await hm(group).updateName(name) }
    @MainActor func remove(group: ServiceGroupModel) async throws { try await home.removeServiceGroup(try hm(group)) }
    @MainActor func add(service: ServiceModel, to group: ServiceGroupModel) async throws { try await hm(group).addService(try hm(service)) }
    @MainActor func remove(service: ServiceModel, from group: ServiceGroupModel) async throws { try await hm(group).removeService(try hm(service)) }
}

extension HomeKitManager {
    /// The homes with their rooms, zones and groups, as they are right now.
    func housekeepingHomes() -> [HousekeepingHomeModel] {
        homeManager.homes.map(HKHome.init)
    }
}
