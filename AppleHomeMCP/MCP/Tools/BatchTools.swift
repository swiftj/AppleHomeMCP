import Foundation
import HomeKit

/// Batch control (roadmap item 7). The logic is in Core/Batch; these tools read the
/// selection, supply the homes and zones, and record each write in the change log.
enum BatchTools {
    static var all: [MCPTool] { [controlDevices, getDevicesState] }

    private static let deviceItem: [String: Any] = [
        "type": "object",
        "properties": [
            "id": ["type": "string", "description": "The device id from list_devices"],
            "name": ["type": "string", "description": "The device name, instead of id"],
            "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
            "home": ["type": "string", "description": "Home name, to tell apart devices that share a name"]
        ]
    ]

    private static let selectionProperties: [String: Any] = [
        "ids": ["type": "array", "items": ["type": "string"], "description": "Device ids from list_devices"],
        "devices": ["type": "array", "items": deviceItem, "description": "Devices by name, with room and home where the name is not unique"],
        "filter": [
            "type": "object",
            "description": "Every matching device. Each field narrows the match.",
            "properties": [
                "room": ["type": "string", "description": "Room name"],
                "zone": ["type": "string", "description": "Zone name (a group of rooms set up in the Home app)"],
                "home": ["type": "string", "description": "Home name"],
                "type": ["type": "string", "description": "Device type such as light, outlet, switch or fan, or a service name such as Lightbulb"]
            ]
        ]
    ]

    private static let actionDescription = "on, off, brightness (with value 0-100), or characteristic (with 'characteristic' and 'value')"

    /// The rooms of a zone, by zone name, from the HomeKit home behind the model.
    @MainActor
    private static func zoneRooms(_ zone: String, _ home: HomeModel) -> [String]? {
        (home as? HKHome)?.home.zones
            .first { $0.name.caseInsensitiveCompare(zone.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }?
            .rooms.map(\.name)
    }

    @MainActor
    private static var homes: [HomeModel] { HomeKitManager.shared.deviceResolver().homes }

    static let controlDevices = MCPTool(
        name: "control_devices",
        description: "Change many devices in one call and get each outcome. Select with 'ids' or 'devices', or with a 'filter' by room, zone, home and type, and give one 'action' for all; or give 'actions', a list of different device and action pairs. Writes run in parallel and each is read back; one failure does not stop the others. With dry_run, returns the resolved devices and planned writes without sending anything.",
        inputSchema: [
            "type": "object",
            "properties": selectionProperties.merging([
                "action": ["type": "string", "description": "What to do to every selected device: \(actionDescription)"],
                "value": ["description": "The value for brightness or characteristic"],
                "characteristic": ["type": "string", "description": "Characteristic name or UUID, for the characteristic action"],
                "actions": [
                    "type": "array",
                    "description": "Instead of a selection and one action: a list of devices, each with its own action",
                    "items": [
                        "type": "object",
                        "properties": (deviceItem["properties"] as? [String: Any] ?? [:]).merging([
                            "action": ["type": "string", "description": actionDescription],
                            "value": ["description": "The value for brightness or characteristic"],
                            "characteristic": ["type": "string", "description": "Characteristic name or UUID"]
                        ]) { current, _ in current }
                    ]
                ],
                "dry_run": ["type": "boolean", "description": "Plan only; change nothing"]
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .control,
        timeout: 60
    ) { arguments in
        let dryRun = (arguments["dry_run"] as? NSNumber)?.boolValue ?? false
        let result = try await ToolSupport.perform {
            let selection = try BatchSelection(arguments: arguments)
            var action: BatchAction?
            if case .pairs = selection {} else { action = try BatchAction(arguments: arguments) }
            return try await BatchExecutor.control(selection, action: action, homes: homes, dryRun: dryRun,
                                                   zoneRooms: { zone, home in zoneRooms(zone, home) })
        }
        if dryRun {
            log("  -> Planned \(result["count"] as? Int ?? 0) devices (dry run)")
        } else {
            ToolSupport.recordBatch(tool: "control_devices", devices: result["devices"] as? [[String: Any]] ?? [])
            let summary = result["summary"] as? [String: Any] ?? [:]
            log("  -> Batch: \(summary["succeeded"] ?? 0) succeeded, \(summary["failed"] ?? 0) failed, \(summary["unreachable"] ?? 0) unreachable")
        }
        return result
    }

    static let getDevicesState = MCPTool(
        name: "get_devices_state",
        description: "The state of many devices in one call, read in parallel: select with 'ids' or 'devices', or with a 'filter' by room, zone, home and type. An unreachable or slow device is still listed, with the values HomeKit has cached.",
        inputSchema: ["type": "object", "properties": selectionProperties, "required": [String]()],
        riskTier: .read,
        timeout: 45
    ) { arguments in
        try await ToolSupport.perform {
            try await BatchState.read(try BatchSelection(arguments: arguments), homes: homes,
                                      zoneRooms: { zone, home in zoneRooms(zone, home) })
        }
    }
}
