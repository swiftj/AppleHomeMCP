import Foundation
import HomeKit

/// Renaming and reorganising (roadmap item 8). The logic is `Housekeeping` in
/// Core/Housekeeping; these tools plan the change, record it and apply it.
enum HousekeepingTools {
    static var all: [MCPTool] {
        [renameDevice, moveDevice, manageRoom, listZones, manageZone, listGroups, manageGroup]
    }

    private static let deviceProperties: [String: Any] = [
        "id": ["type": "string", "description": "The device id from list_devices (accessory UUID, or a service UUID). Preferred over name."],
        "name": ["type": "string", "description": "The device's current name. Use with room and home if the name is not unique."],
        "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
        "home": ["type": "string", "description": "Home name, to tell apart devices that share a name"]
    ]

    private static let dryRun: [String: Any] = ["type": "boolean", "description": "Validate and return what would change without changing anything"]

    private static func containerProperties(_ kind: String, list: String) -> [String: Any] {
        [
            "id": ["type": "string", "description": "The \(kind) id from \(list). Preferred over name."],
            "name": ["type": "string", "description": "The \(kind) name; for create, the name of the new \(kind)"],
            "home": ["type": "string", "description": "Home name; needed only when homes share the name, or to create with several homes and no primary one"],
            "new_name": ["type": "string", "description": "For rename: the new name"],
            "dry_run": dryRun
        ]
    }

    @MainActor
    private static var homes: [HousekeepingHomeModel] { HomeKitManager.shared.housekeepingHomes() }

    /// Plans the change (a refusal is logged as such), then returns the preview for a
    /// dry run or applies it inside the change log.
    @MainActor
    private static func run(_ tool: String, _ arguments: [String: Any],
                            _ planner: @MainActor ([String: Any], [HousekeepingHomeModel]) throws -> HousekeepingPlan) async throws -> [String: Any] {
        let plan: HousekeepingPlan
        do {
            plan = try planner(arguments, homes)
        } catch {
            let translated = ToolSupport.toolError(error)
            if arguments["dry_run"] as? Bool != true {
                ToolSupport.recordRefusal(tool: tool, arguments: arguments, error: translated.message, detail: arguments["action"] as? String)
            }
            throw translated
        }
        if arguments["dry_run"] as? Bool == true {
            return plan.preview.merging(["dryRun": true]) { _, new in new }
        }
        let result = try await ToolSupport.logged(tool: tool, subject: plan.subject, detail: plan.detail) { try await plan.apply() }
        log("  -> \(tool): \(plan.detail)")
        return result
    }

    static let renameDevice = MCPTool(
        name: "rename_device",
        description: "Rename an accessory together with its services that carry the same name (the Home app shows the service name), or one service alone when 'service' is given. Returns the old and new names. Siri and anything that refers to the device by name follow the new name; ids do not change.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "service": ["type": "string", "description": "Service id, name or type, to rename that service instead of the accessory"],
                "new_name": ["type": "string", "description": "The new name"],
                "dry_run": dryRun
            ]) { current, _ in current },
            "required": ["new_name"]
        ],
        riskTier: .configure,
        timeout: 30
    ) { arguments in
        try await run("rename_device", arguments) { try Housekeeping.planRename($0, in: $1) }
    }

    static let moveDevice = MCPTool(
        name: "move_device",
        description: "Move an accessory to another room of its home. Returns the old and new rooms. 'default' as the room means the home's default room.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "to_room": ["type": "string", "description": "The room to move it to, by name or id (see list_rooms)"],
                "dry_run": dryRun
            ]) { current, _ in current },
            "required": ["to_room"]
        ],
        riskTier: .configure,
        timeout: 30
    ) { arguments in
        try await run("move_device", arguments) { try Housekeeping.planMove($0, in: $1) }
    }

    static let manageRoom = MCPTool(
        name: "manage_room",
        description: "Create, rename or delete a room. Deleting a room moves its accessories to the home's default room and takes it out of its zones; the result (and a dry run) says how many accessories move and which.",
        inputSchema: [
            "type": "object",
            "properties": containerProperties("room", list: "list_rooms").merging([
                "action": ["type": "string", "enum": Housekeeping.roomActions, "description": "create, rename or delete"]
            ]) { current, _ in current },
            "required": ["action"]
        ],
        riskTier: .configure,
        timeout: 30
    ) { arguments in
        try await run("manage_room", arguments) { try Housekeeping.planRoom($0, in: $1) }
    }

    static let listZones = MCPTool(
        name: "list_zones",
        description: "Every zone (a named set of rooms, such as Upstairs) in each home, with its rooms.",
        riskTier: .read
    ) { _ in
        let listed = await MainActor.run { Housekeeping.listZones(homes) }
        let count = listed.reduce(0) { $0 + (($1["zones"] as? [Any])?.count ?? 0) }
        log("  -> Found \(count) zones")
        return ["homes": listed, "count": count]
    }

    static let manageZone = MCPTool(
        name: "manage_zone",
        description: "Create a zone (optionally with rooms), rename or delete one, or add and remove rooms. Deleting a zone leaves its rooms and devices alone.",
        inputSchema: [
            "type": "object",
            "properties": containerProperties("zone", list: "list_zones").merging([
                "action": ["type": "string", "enum": Housekeeping.zoneActions, "description": "create, rename, delete, add_rooms or remove_rooms"],
                "rooms": ["type": "array", "items": ["type": "string"], "description": "Room names or ids, for create, add_rooms and remove_rooms"]
            ]) { current, _ in current },
            "required": ["action"]
        ],
        riskTier: .configure,
        timeout: 60
    ) { arguments in
        try await run("manage_zone", arguments) { try Housekeeping.planZone($0, in: $1) }
    }

    static let listGroups = MCPTool(
        name: "list_groups",
        description: "Every service group (services controlled as one in the Home app) in each home, with its services, their devices and rooms.",
        riskTier: .read
    ) { _ in
        let listed = await MainActor.run { Housekeeping.listGroups(homes) }
        let count = listed.reduce(0) { $0 + (($1["groups"] as? [Any])?.count ?? 0) }
        log("  -> Found \(count) groups")
        return ["homes": listed, "count": count]
    }

    static let manageGroup = MCPTool(
        name: "manage_group",
        description: "Create a service group (optionally with services), rename or delete one, or add and remove services. Each service is given as a device (id, or name with optional room) and, when the device has several services, 'service'. Deleting a group leaves its devices alone.",
        inputSchema: [
            "type": "object",
            "properties": containerProperties("group", list: "list_groups").merging([
                "action": ["type": "string", "enum": Housekeeping.groupActions, "description": "create, rename, delete, add_services or remove_services"],
                "services": ["type": "array", "description": "The services, for create, add_services and remove_services",
                             "items": ["type": "object", "properties": [
                                "id": ["type": "string", "description": "The device id from list_devices, or a service id"],
                                "name": ["type": "string", "description": "The device name, instead of id"],
                                "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
                                "service": ["type": "string", "description": "Service id, name or type, when the device has more than one"]
                             ]]]
            ]) { current, _ in current },
            "required": ["action"]
        ],
        riskTier: .configure,
        timeout: 60
    ) { arguments in
        try await run("manage_group", arguments) { try Housekeeping.planGroup($0, in: $1) }
    }
}
