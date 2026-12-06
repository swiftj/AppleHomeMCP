import Foundation
import HomeKit

/// Homes, rooms and the device tools inherited from upstream.
enum DeviceTools {
    private static var homeKit: HomeKitManager { HomeKitManager.shared }

    /// The arguments every device-addressed tool accepts. See `DeviceSelector`.
    private static let deviceProperties: [String: Any] = [
        "id": ["type": "string", "description": "The device id from list_devices (accessory UUID, or a service UUID). Preferred over name."],
        "name": ["type": "string", "description": "The name of the device. Use with room and home if the name is not unique."],
        "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
        "home": ["type": "string", "description": "Home name, to tell apart devices that share a name"],
        "service": ["type": "string", "description": "Service id or name, for a device with several controllable services (see 'services' in list_devices)"]
    ]

    @MainActor
    private static var homes: [HomeModel] { homeKit.deviceResolver().homes }

    static var all: [MCPTool] {
        [listDevices, listRooms, getDeviceState, controlDevice, listHomes]
    }

    static let listDevices = MCPTool(
        name: "list_devices",
        description: "List HomeKit devices: id, name, room, home, type, reachability, manufacturer, model, battery where the device reports one, and each of its services with the actions control_device accepts for it. Optional filters: room, home, type (such as lock, light, window_covering, sensor), reachable and low_battery.",
        inputSchema: [
            "type": "object",
            "properties": [
                "room": ["type": "string", "description": "Only devices in this room"],
                "home": ["type": "string", "description": "Only devices in this home"],
                "type": ["type": "string", "description": "Only devices of this type, or with a service of this type: \(DeviceListing.typePrecedence.joined(separator: ", "))"],
                "reachable": ["type": "boolean", "description": "Only reachable (true) or unreachable (false) devices"],
                "low_battery": ["type": "boolean", "description": "Only devices reporting a low battery (true) or not (false)"]
            ],
            "required": [String]()
        ],
        riskTier: .read
    ) { arguments in
        let devices = try await ToolSupport.perform {
            try DeviceListing.list(homes, filter: try DeviceFilter(arguments: arguments))
        }
        log("  -> Found \(devices.count) devices")
        return ["devices": devices, "count": devices.count]
    }

    static let listRooms = MCPTool(
        name: "list_rooms",
        description: "List all rooms in all HomeKit homes.",
        riskTier: .read
    ) { _ in
        let rooms = await MainActor.run { homeKit.listRooms() }
        log("  -> Found \(rooms.count) rooms")
        return ["rooms": rooms, "count": rooms.count]
    }

    static let listHomes = MCPTool(
        name: "list_homes",
        description: "List all HomeKit homes configured on this Mac.",
        riskTier: .read
    ) { _ in
        let homes = await MainActor.run { homeKit.listHomes() }
        log("  -> Found \(homes.count) homes")
        return ["homes": homes, "count": homes.count]
    }

    static let getDeviceState = MCPTool(
        name: "get_device_state",
        description: "The current state of one device, read fresh: every readable value of each of its services by name, with enums decoded (lockCurrentState: secured, currentDoorState: closing, currentPosition: 40), the actions each service accepts, and battery. Address it by id, or by name with optional room and home; give 'service' for one service only. An ambiguous name returns the candidates.",
        inputSchema: ["type": "object", "properties": deviceProperties, "required": [String]()],
        riskTier: .read,
        timeout: 30
    ) { arguments in
        var state = try await ToolSupport.perform {
            try await DeviceControl.state(try DeviceSelector(arguments: arguments), homes: homes)
        }
        state["success"] = true
        log("  -> State for '\(state["name"] as? String ?? "")'")
        return state
    }

    static let controlDevice = MCPTool(
        name: "control_device",
        description: "Control one device and read the result back. Address it by id, or by name with optional room and home. Actions: on, off, toggle; brightness (0-100), color ({hue, saturation}), color_temperature (lights); lock, unlock (locks); open, close (garage doors, doors, windows, blinds); position (0-100), stop, tilt (blinds, windows, doors); speed (0-100), direction, oscillate (fans); arm_home, arm_away, arm_night, disarm (security systems); duration in seconds (valves); volume, mute, unmute (speakers); or characteristic, with 'characteristic' and 'value'. list_devices shows which actions each device accepts.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "action": ["type": "string", "description": "One of: \(BatchActionTable.actionNames.joined(separator: ", "))"],
                "value": ["description": "The value, for actions that take one"],
                "characteristic": ["type": "string", "description": "Characteristic name or UUID, for the characteristic action"]
            ]) { current, _ in current },
            "required": ["action"]
        ],
        riskTier: .control,
        timeout: 30
    ) { arguments in
        do {
            let entry = try await control(arguments)
            var logged = entry
            logged["status"] = BatchDeviceResult.Status.succeeded.rawValue
            ToolSupport.recordBatch(tool: "control_device", devices: [logged])
            log("  -> \(entry["action"] as? String ?? "") on '\(entry["name"] as? String ?? "")'")
            return entry
        } catch {
            let translated = ToolSupport.toolError(error)
            ToolSupport.recordRefusal(tool: "control_device", arguments: arguments, error: translated.message,
                                      detail: arguments["action"] as? String,
                                      attempted: (error as? DeviceError)?.attempted ?? false)
            throw translated
        }
    }

    @MainActor
    private static func control(_ arguments: [String: Any]) async throws -> [String: Any] {
        try await DeviceControl.perform(try BatchAction(arguments: arguments),
                                        on: try DeviceSelector(arguments: arguments), homes: homes)
    }
}
