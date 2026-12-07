import Foundation

/// Renaming and reorganising: devices, rooms, zones and service groups. Every change is
/// first made into a `HousekeepingPlan`, so a dry run and the real call share validation.
@MainActor
enum Housekeeping {
    static let roomActions = ["create", "rename", "delete"]
    static let zoneActions = ["create", "rename", "delete", "add_rooms", "remove_rooms"]
    static let groupActions = ["create", "rename", "delete", "add_services", "remove_services"]

    private static let accessoryInformation = HAPUUID.normalize("3E")

    // MARK: - Arguments

    private static func same(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    private static func string(_ key: String, in arguments: [String: Any]) throws -> String? {
        guard let raw = arguments[key], !(raw is NSNull) else { return nil }
        guard let text = raw as? String else { throw HousekeepingError.invalid(field: key, reason: "expected a string") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func required(_ key: String, in arguments: [String: Any]) throws -> String {
        guard let value = try string(key, in: arguments) else { throw HousekeepingError.invalid(field: key, reason: "a name is required") }
        return value
    }

    private static func action(_ arguments: [String: Any], from available: [String]) throws -> String {
        let action = try string("action", in: arguments)?.lowercased()
        guard let action, available.contains(action) else { throw HousekeepingError.unknownAction(action: action, available: available) }
        return action
    }

    static func home(_ query: String?, in homes: [HousekeepingHomeModel]) throws -> HousekeepingHomeModel {
        if let query {
            guard let home = homes.first(where: { same($0.name, query) || same($0.id, query) }) else {
                throw HousekeepingError.homeNotFound(home: query, available: homes.map(\.name))
            }
            return home
        }
        if homes.count == 1 { return homes[0] }
        guard let primary = homes.first(where: \.isPrimary) else { throw HousekeepingError.homeRequired(available: homes.map(\.name)) }
        return primary
    }

    /// Finds a room, zone or group by `id` in any home, or by `name`, optionally within `home`.
    private static func find<T>(_ kind: String, _ arguments: [String: Any], in homes: [HousekeepingHomeModel],
                                items: (HousekeepingHomeModel) -> [T], id: (T) -> String, name: (T) -> String) throws -> (home: HousekeepingHomeModel, item: T) {
        if let wanted = try string("id", in: arguments) {
            for home in homes {
                if let found = items(home).first(where: { same(id($0), wanted) }) { return (home, found) }
            }
            throw HousekeepingError.notFound(kind: kind, query: wanted, available: homes.flatMap { items($0).map(name) })
        }
        guard let wanted = try string("name", in: arguments) else { throw HousekeepingError.missing(kind: kind) }
        var searched = homes
        if let home = try string("home", in: arguments) { searched = [try self.home(home, in: homes)] }
        let matches = searched.flatMap { home in items(home).filter { same(name($0), wanted) }.map { (home, $0) } }
        switch matches.count {
        case 1: return matches[0]
        case 0: throw HousekeepingError.notFound(kind: kind, query: wanted, available: searched.flatMap { items($0).map(name) })
        default: throw HousekeepingError.ambiguous(kind: kind, name: wanted, candidates: matches.map { ["id": id($0.1), "home": $0.0.name] })
        }
    }

    private static func room(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> (home: HousekeepingHomeModel, item: RoomModel) {
        try find("room", arguments, in: homes, items: { $0.rooms }, id: { $0.id }, name: { $0.name })
    }

    private static func zone(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> (home: HousekeepingHomeModel, item: ZoneModel) {
        try find("zone", arguments, in: homes, items: { $0.zones }, id: { $0.id }, name: { $0.name })
    }

    private static func group(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> (home: HousekeepingHomeModel, item: ServiceGroupModel) {
        try find("group", arguments, in: homes, items: { $0.groups }, id: { $0.id }, name: { $0.name })
    }

    private static func free(_ name: String, kind: String, among existing: [String]) throws {
        if existing.contains(where: { same($0, name) }) { throw HousekeepingError.nameTaken(kind: kind, name: name) }
    }

    /// The room of `home` named or identified by `query`; "default" and the default room's own name mean the default room.
    private static func room(_ query: String, in home: HousekeepingHomeModel) throws -> RoomModel {
        if let room = home.rooms.first(where: { same($0.id, query) || same($0.name, query) }) { return room }
        if same(query, "default") || same(query, home.defaultRoom.name) || same(query, home.defaultRoom.id) { return home.defaultRoom }
        throw HousekeepingError.notFound(kind: "room", query: query, available: home.rooms.map(\.name))
    }

    private static func accessories(in room: RoomModel, of home: HomeModel) -> [AccessoryModel] {
        home.accessories.filter { $0.room?.id == room.id }
    }

    private static func housekeepingHome(of device: ResolvedDevice, in homes: [HousekeepingHomeModel]) throws -> HousekeepingHomeModel {
        guard let home = homes.first(where: { $0.id == device.home.id }) else {
            throw HousekeepingError.homeNotFound(home: device.home.name, available: homes.map(\.name))
        }
        return home
    }

    /// The service of `device` the arguments name, or nil when they name the accessory.
    private static func namedService(_ arguments: [String: Any], device: ResolvedDevice, resolver: DeviceResolver, required: Bool) throws -> ServiceModel? {
        let selector = try string("service", in: arguments)
        guard required || selector != nil || device.service != nil else { return nil }
        let types = Set(device.accessory.services.map { HAPUUID.normalize($0.typeUUID) }.filter { $0 != accessoryInformation })
        if let selector, let byType = device.accessory.services.filter({ same(HAPCatalogue.serviceName(for: $0.typeUUID), selector) }).onlyElement {
            return byType
        }
        return try resolver.service(of: device, matching: selector, acceptableTypes: types)
    }

    private static func resolve(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> (ResolvedDevice, DeviceResolver) {
        var addressing = arguments
        addressing.removeValue(forKey: "service")
        let resolver = DeviceResolver(homes: homes)
        return (try resolver.resolve(DeviceSelector(arguments: addressing)), resolver)
    }

    // MARK: - Devices

    /// `rename_device`: the accessory together with its services of the same name, or one
    /// service alone when `service` is given.
    static func planRename(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> HousekeepingPlan {
        let newName = try required("new_name", in: arguments)
        let (device, resolver) = try resolve(arguments, in: homes)
        let home = try housekeepingHome(of: device, in: homes)
        let service = try namedService(arguments, device: device, resolver: resolver, required: false)
        let accessory = device.accessory
        let old = service?.name ?? accessory.name
        var result: [String: Any] = ["kind": service == nil ? "accessory" : "service", "id": service?.id ?? accessory.id,
                                     "previousName": old, "name": newName, "home": home.name, "changed": old != newName]
        if service != nil { result["accessory"] = accessory.name }
        if let room = accessory.room?.name { result["room"] = room }
        // The Home app shows the service's name on the tile, so services that carry
        // the accessory's old name follow it. Differently named services are left alone.
        let followers = service == nil
            ? accessory.services.filter { HAPUUID.normalize($0.typeUUID) != accessoryInformation && same($0.name, old) && $0.name != newName }
            : []
        if !followers.isEmpty {
            result["servicesRenamed"] = followers.map { ["id": $0.id, "type": HAPCatalogue.serviceName(for: $0.typeUUID)] }
            result["changed"] = true
        }
        let frozen = result
        return HousekeepingPlan(
            subject: old,
            detail: "rename \(service == nil ? "accessory" : "service") '\(old)' -> '\(newName)'"
                + (followers.isEmpty ? "" : " and its \(followers.count) service\(followers.count == 1 ? "" : "s") of the same name"),
            preview: frozen
        ) {
            if let service {
                if old != newName { try await home.rename(service: service, to: newName) }
            } else {
                if old != newName { try await home.rename(accessory: accessory, to: newName) }
                for follower in followers { try await home.rename(service: follower, to: newName) }
            }
            return frozen.merging(["success": true]) { _, new in new }
        }
    }

    /// `move_device`: assigns the accessory to `to_room`.
    static func planMove(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> HousekeepingPlan {
        let target = try required("to_room", in: arguments)
        let (device, _) = try resolve(arguments, in: homes)
        let home = try housekeepingHome(of: device, in: homes)
        let room = try self.room(target, in: home)
        let accessory = device.accessory
        let old = accessory.room ?? home.defaultRoom
        let result: [String: Any] = ["id": accessory.id, "name": accessory.name, "previousRoom": old.name, "room": room.name,
                                     "home": home.name, "changed": old.id != room.id]
        return HousekeepingPlan(
            subject: accessory.name,
            detail: "move from room '\(old.name)' -> '\(room.name)'",
            preview: result
        ) {
            if old.id != room.id { try await home.move(accessory, to: room) }
            return result.merging(["success": true]) { _, new in new }
        }
    }

    // MARK: - Rooms

    static func listRooms(_ homes: [HousekeepingHomeModel]) -> [[String: Any]] {
        homes.flatMap { home in
            home.rooms.map { ["id": $0.id, "name": $0.name, "homeName": home.name, "accessoryCount": accessories(in: $0, of: home).count] }
        }
    }

    /// `manage_room`: create, rename or delete.
    static func planRoom(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> HousekeepingPlan {
        switch try action(arguments, from: roomActions) {
        case "create":
            let name = try required("name", in: arguments)
            let home = try self.home(try string("home", in: arguments), in: homes)
            try free(name, kind: "room", among: home.rooms.map(\.name))
            let result: [String: Any] = ["action": "create", "name": name, "home": home.name]
            return HousekeepingPlan(subject: name, detail: "create room '\(name)'", preview: result) {
                let room = try await home.addRoom(named: name)
                return result.merging(["success": true, "id": room.id]) { _, new in new }
            }
        case "rename":
            let (home, room) = try self.room(arguments, in: homes)
            let newName = try required("new_name", in: arguments)
            let old = room.name
            try free(newName, kind: "room", among: home.rooms.filter { $0.id != room.id }.map(\.name))
            let result: [String: Any] = ["action": "rename", "id": room.id, "previousName": old, "name": newName, "home": home.name,
                                         "changed": old != newName]
            return HousekeepingPlan(subject: old, detail: "rename room '\(old)' -> '\(newName)'", preview: result) {
                if old != newName { try await home.rename(room: room, to: newName) }
                return result.merging(["success": true]) { _, new in new }
            }
        default:
            let (home, room) = try self.room(arguments, in: homes)
            let moved = accessories(in: room, of: home).map(\.name)
            let zones = home.zones.filter { zone in zone.rooms.contains { $0.id == room.id } }.map(\.name)
            var result: [String: Any] = ["action": "delete", "id": room.id, "name": room.name, "home": home.name,
                                         "accessoriesMoved": moved.count, "accessories": moved, "movedTo": home.defaultRoom.name,
                                         "removedFromZones": zones]
            if !moved.isEmpty {
                result["note"] = "\(moved.count) accessor\(moved.count == 1 ? "y moves" : "ies move") to the home's default room '\(home.defaultRoom.name)'."
            }
            let frozen = result
            return HousekeepingPlan(
                subject: room.name,
                detail: "delete room '\(room.name)'; accessories moved to '\(home.defaultRoom.name)': \(moved.isEmpty ? "none" : moved.joined(separator: ", "))"
                    + (zones.isEmpty ? "" : "; was in zones: \(zones.joined(separator: ", "))"),
                preview: frozen
            ) {
                try await home.remove(room: room)
                return frozen.merging(["success": true]) { _, new in new }
            }
        }
    }

    // MARK: - Zones

    static func summary(_ zone: ZoneModel) -> [String: Any] {
        ["id": zone.id, "name": zone.name, "rooms": zone.rooms.map(\.name), "roomCount": zone.rooms.count]
    }

    static func listZones(_ homes: [HousekeepingHomeModel]) -> [[String: Any]] {
        homes.map { home in
            ["home": home.name, "homeId": home.id,
             "zones": home.zones.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.map(summary)]
        }
    }

    private static func names(_ key: String, in arguments: [String: Any]) throws -> [String] {
        guard let raw = arguments[key], !(raw is NSNull) else { return [] }
        guard let list = raw as? [String] else { throw HousekeepingError.invalid(field: key, reason: "expected a list of names or ids") }
        return list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// `manage_zone`: create (optionally with rooms), rename, delete, add_rooms, remove_rooms.
    static func planZone(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> HousekeepingPlan {
        let action = try self.action(arguments, from: zoneActions)
        switch action {
        case "create":
            let name = try required("name", in: arguments)
            let home = try self.home(try string("home", in: arguments), in: homes)
            try free(name, kind: "zone", among: home.zones.map(\.name))
            let rooms = try names("rooms", in: arguments).map { try self.room($0, in: home) }
            let result: [String: Any] = ["action": action, "name": name, "home": home.name, "rooms": rooms.map(\.name)]
            return HousekeepingPlan(subject: name, detail: "create zone '\(name)' with rooms: \(rooms.isEmpty ? "none" : rooms.map(\.name).joined(separator: ", "))",
                                    preview: result) {
                let zone = try await home.addZone(named: name)
                for room in rooms { try await home.add(room: room, to: zone) }
                return result.merging(["success": true, "id": zone.id]) { _, new in new }
            }
        case "rename":
            let (home, zone) = try self.zone(arguments, in: homes)
            let newName = try required("new_name", in: arguments)
            let old = zone.name
            try free(newName, kind: "zone", among: home.zones.filter { $0.id != zone.id }.map(\.name))
            let result: [String: Any] = ["action": action, "id": zone.id, "previousName": old, "name": newName, "home": home.name,
                                         "changed": old != newName]
            return HousekeepingPlan(subject: old, detail: "rename zone '\(old)' -> '\(newName)'", preview: result) {
                if old != newName { try await home.rename(zone: zone, to: newName) }
                return result.merging(["success": true]) { _, new in new }
            }
        case "delete":
            let (home, zone) = try self.zone(arguments, in: homes)
            let rooms = zone.rooms.map(\.name)
            let result: [String: Any] = ["action": action, "id": zone.id, "name": zone.name, "home": home.name, "rooms": rooms]
            return HousekeepingPlan(subject: zone.name, detail: "delete zone '\(zone.name)'; it held rooms: \(rooms.isEmpty ? "none" : rooms.joined(separator: ", "))",
                                    preview: result) {
                try await home.remove(zone: zone)
                return result.merging(["success": true]) { _, new in new }
            }
        default:
            let adding = action == "add_rooms"
            let (home, zone) = try self.zone(arguments, in: homes)
            let asked = try names("rooms", in: arguments)
            guard !asked.isEmpty else { throw HousekeepingError.invalid(field: "rooms", reason: "give at least one room") }
            let rooms = try asked.map { try self.room($0, in: home) }
            let members = Set(zone.rooms.map(\.id))
            // Rooms already in (or already out of) the zone need no call.
            let changing = rooms.filter { members.contains($0.id) != adding }
            let before = zone.rooms.map(\.name)
            let after = adding ? before + changing.map(\.name) : before.filter { name in !changing.contains { $0.name == name } }
            let result: [String: Any] = ["action": action, "id": zone.id, "name": zone.name, "home": home.name,
                                         adding ? "added" : "removed": changing.map(\.name), "previousRooms": before, "rooms": after]
            return HousekeepingPlan(subject: zone.name,
                                    detail: "\(adding ? "add rooms to" : "remove rooms from") zone '\(zone.name)': \(changing.isEmpty ? "none" : changing.map(\.name).joined(separator: ", "))",
                                    preview: result) {
                for room in changing {
                    if adding { try await home.add(room: room, to: zone) } else { try await home.remove(room: room, from: zone) }
                }
                return result.merging(["success": true]) { _, new in new }
            }
        }
    }

    // MARK: - Groups

    private static func describe(_ service: ServiceModel, in home: HomeModel) -> [String: Any] {
        var entry: [String: Any] = ["id": service.id, "name": service.name, "type": HAPCatalogue.serviceName(for: service.typeUUID)]
        if let accessory = home.accessories.first(where: { accessory in accessory.services.contains { $0.id == service.id } }) {
            entry["accessory"] = accessory.name
            entry["accessoryId"] = accessory.id
            if let room = accessory.room?.name { entry["room"] = room }
        }
        return entry
    }

    static func listGroups(_ homes: [HousekeepingHomeModel]) -> [[String: Any]] {
        homes.map { home in
            ["home": home.name, "homeId": home.id,
             "groups": home.groups.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.map { group in
                ["id": group.id, "name": group.name, "serviceCount": group.services.count,
                 "services": group.services.map { describe($0, in: home) }] as [String: Any]
             }]
        }
    }

    /// The `services` argument: device selectors, each with an optional `service`. All must be in `home`.
    private static func services(_ arguments: [String: Any], in home: HousekeepingHomeModel) throws -> [ServiceModel] {
        guard let raw = arguments["services"], !(raw is NSNull) else { return [] }
        guard let list = raw as? [[String: Any]] else {
            throw HousekeepingError.invalid(field: "services", reason: "expected a list of objects with id or name, and optionally room and service")
        }
        return try list.map { item in
            let (device, resolver) = try resolve(item, in: [home])
            // required: a group holds services, so an accessory must narrow down to one.
            return try namedService(item, device: device, resolver: resolver, required: true)!
        }
    }

    private static func label(_ services: [ServiceModel], in home: HomeModel) -> String {
        services.isEmpty ? "none" : services.map { service in
            let entry = describe(service, in: home)
            return "\(entry["accessory"] as? String ?? "?")/\(service.name) (\(service.id))"
        }.joined(separator: ", ")
    }

    /// `manage_group`: create (optionally with services), rename, delete, add_services, remove_services.
    static func planGroup(_ arguments: [String: Any], in homes: [HousekeepingHomeModel]) throws -> HousekeepingPlan {
        let action = try self.action(arguments, from: groupActions)
        switch action {
        case "create":
            let name = try required("name", in: arguments)
            let home = try self.home(try string("home", in: arguments), in: homes)
            try free(name, kind: "group", among: home.groups.map(\.name))
            let services = try self.services(arguments, in: home)
            let result: [String: Any] = ["action": action, "name": name, "home": home.name, "services": services.map { describe($0, in: home) }]
            return HousekeepingPlan(subject: name, detail: "create group '\(name)' with services: \(label(services, in: home))", preview: result) {
                let group = try await home.addGroup(named: name)
                for service in services { try await home.add(service: service, to: group) }
                return result.merging(["success": true, "id": group.id]) { _, new in new }
            }
        case "rename":
            let (home, group) = try self.group(arguments, in: homes)
            let newName = try required("new_name", in: arguments)
            let old = group.name
            try free(newName, kind: "group", among: home.groups.filter { $0.id != group.id }.map(\.name))
            let result: [String: Any] = ["action": action, "id": group.id, "previousName": old, "name": newName, "home": home.name,
                                         "changed": old != newName]
            return HousekeepingPlan(subject: old, detail: "rename group '\(old)' -> '\(newName)'", preview: result) {
                if old != newName { try await home.rename(group: group, to: newName) }
                return result.merging(["success": true]) { _, new in new }
            }
        case "delete":
            let (home, group) = try self.group(arguments, in: homes)
            let result: [String: Any] = ["action": action, "id": group.id, "name": group.name, "home": home.name,
                                         "services": group.services.map { describe($0, in: home) }]
            return HousekeepingPlan(subject: group.name, detail: "delete group '\(group.name)'; it held services: \(label(group.services, in: home))",
                                    preview: result) {
                try await home.remove(group: group)
                return result.merging(["success": true]) { _, new in new }
            }
        default:
            let adding = action == "add_services"
            let (home, group) = try self.group(arguments, in: homes)
            let asked = try services(arguments, in: home)
            guard !asked.isEmpty else { throw HousekeepingError.invalid(field: "services", reason: "give at least one service") }
            let members = Set(group.services.map(\.id))
            let changing = asked.filter { members.contains($0.id) != adding }
            let result: [String: Any] = ["action": action, "id": group.id, "name": group.name, "home": home.name,
                                         adding ? "added" : "removed": changing.map { describe($0, in: home) },
                                         "previousServiceCount": group.services.count,
                                         "serviceCount": group.services.count + (adding ? changing.count : -changing.count)]
            return HousekeepingPlan(subject: group.name,
                                    detail: "\(adding ? "add services to" : "remove services from") group '\(group.name)': \(label(changing, in: home))",
                                    preview: result) {
                for service in changing {
                    if adding { try await home.add(service: service, to: group) } else { try await home.remove(service: service, from: group) }
                }
                return result.merging(["success": true]) { _, new in new }
            }
        }
    }
}

private extension Array {
    /// The element, when there is exactly one.
    var onlyElement: Element? { count == 1 ? self[0] : nil }
}
