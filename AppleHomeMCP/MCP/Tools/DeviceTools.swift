import Foundation

/// Homes, rooms and name-addressed device tools inherited from upstream.
enum DeviceTools {
    private static var homeKit: HomeKitManager { HomeKitManager.shared }

    private static let nameSchema: [String: Any] = [
        "type": "object",
        "properties": ["name": ["type": "string", "description": "The name of the device"]],
        "required": ["name"]
    ]

    static var all: [MCPTool] {
        [listDevices, listRooms, getDeviceState, controlDevice, listHomes]
    }

    static let listDevices = MCPTool(
        name: "list_devices",
        description: "List all HomeKit devices with their names, rooms, types, source, and reachability status.",
        riskTier: .read
    ) { _ in
        let devices = await MainActor.run { homeKit.listDevices() }.map { d -> [String: Any] in
            [
                "id": d["id"] as? String ?? "",
                "name": d["name"] as? String ?? "",
                "room": d["room"] as? String ?? "Unknown",
                "type": d["type"] as? String ?? "unknown",
                "reachable": d["reachable"] as? Bool ?? false,
                "source": "HomeKit",
                "manufacturer": d["manufacturer"] as? String ?? "Unknown",
                "model": d["model"] as? String ?? "Unknown"
            ]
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
        description: "Get the current state of a HomeKit device (on/off, brightness, color, etc.).",
        inputSchema: nameSchema,
        riskTier: .read
    ) { arguments in
        let name = arguments["name"] as? String ?? ""
        let state: [String: Any] = await onMainQueue { done in
            homeKit.getDeviceState(name: name, completion: done)
        }
        log("  -> State for '\(name)'")
        return try unwrap(state)
    }

    static let controlDevice = MCPTool(
        name: "control_device",
        description: "Control a HomeKit device. Actions: on, off, toggle, brightness (0-100), color ({hue, saturation}), lock, unlock, open, close.",
        inputSchema: [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "The name of the device"],
                "action": ["type": "string", "description": "Action: on, off, toggle, brightness, color, lock, unlock, open, close"],
                "value": ["description": "Value for the action"]
            ],
            "required": ["name", "action"]
        ],
        // Becomes Control once locks and garage doors move behind the safety gate (roadmap item 9).
        riskTier: .secure
    ) { arguments in
        let name = arguments["name"] as? String ?? ""
        let action = arguments["action"] as? String ?? ""
        let value = arguments["value"]
        let result: [String: Any] = await onMainQueue { done in
            homeKit.controlDevice(name: name, action: action, value: value, completion: done)
        }
        guard result["success"] as? Bool == true else {
            throw MCPToolError(result["error"] as? String ?? "Control failed", extra: ["action": action])
        }
        return ["success": true, "action": action, "newState": result, "error": NSNull()]
    }

    /// HomeKitManager reports failures as a dictionary with an `error` key; turn those into thrown errors.
    private static func unwrap(_ result: [String: Any]) throws -> [String: Any] {
        guard let message = result["error"] as? String else {
            var output = result
            output["success"] = true
            return output
        }
        var extra = result
        extra.removeValue(forKey: "error")
        extra.removeValue(forKey: "success")
        throw MCPToolError(message, extra: extra)
    }
}
