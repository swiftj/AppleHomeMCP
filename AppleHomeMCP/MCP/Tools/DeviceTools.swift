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

    /// Resolves the device and service a call is about. Must run on the main queue.
    private static func resolve(_ arguments: [String: Any]) throws -> (HMAccessory, HMService) {
        do {
            let selector = try DeviceSelector(arguments: arguments)
            let resolver = homeKit.deviceResolver()
            let device = try resolver.resolve(selector)
            let service = try resolver.service(of: device, matching: selector.service,
                                               acceptableTypes: HomeKitManager.controllableServiceTypes)
            guard let accessory = (device.accessory as? HKAccessory)?.accessory,
                  let hmService = (service as? HKService)?.service else {
                throw MCPToolError("Device not found")
            }
            return (accessory, hmService)
        } catch let error as AddressingError {
            throw MCPToolError(error.message, extra: error.fields)
        }
    }

    static var all: [MCPTool] {
        [listDevices, listRooms, getDeviceState, controlDevice, listHomes]
    }

    static let listDevices = MCPTool(
        name: "list_devices",
        description: "List all HomeKit devices with their ids, names, rooms, types, source, and reachability status. Devices with several controllable services also list them under 'services'.",
        riskTier: .read
    ) { _ in
        let devices = await MainActor.run { homeKit.listDevices() }.map { d -> [String: Any] in
            var device: [String: Any] = [
                "id": d["id"] as? String ?? "",
                "name": d["name"] as? String ?? "",
                "room": d["room"] as? String ?? "Unknown",
                "home": d["home"] as? String ?? "Unknown",
                "type": d["type"] as? String ?? "unknown",
                "reachable": d["reachable"] as? Bool ?? false,
                "source": "HomeKit",
                "manufacturer": d["manufacturer"] as? String ?? "Unknown",
                "model": d["model"] as? String ?? "Unknown"
            ]
            if let services = d["services"] { device["services"] = services }
            return device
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
        description: "Get the current state of a HomeKit device (on/off, brightness, color, etc.). Address it by id, or by name with optional room and home. An ambiguous name returns the candidates.",
        inputSchema: ["type": "object", "properties": deviceProperties, "required": [String]()],
        riskTier: .read
    ) { arguments in
        let outcome: Result<[String: Any], Error> = await onMainQueue { done in
            do {
                let (accessory, service) = try resolve(arguments)
                homeKit.getDeviceState(accessory: accessory, service: service) { done(.success($0)) }
            } catch {
                done(.failure(error))
            }
        }
        let state = try unwrap(outcome.get())
        log("  -> State for '\(state["name"] as? String ?? "")'")
        return state
    }

    static let controlDevice = MCPTool(
        name: "control_device",
        description: "Control a HomeKit device. Address it by id, or by name with optional room and home. Actions: on, off, toggle, brightness (0-100), color ({hue, saturation}). Locks, garage doors, doors and security systems need control_secure_device.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "action": ["type": "string", "description": "Action: on, off, toggle, brightness, color"],
                "value": ["description": "Value for the action"]
            ]) { current, _ in current },
            "required": ["action"]
        ],
        riskTier: .control
    ) { arguments in
        let action = arguments["action"] as? String ?? ""
        let value = arguments["value"]
        let result = try await ToolSupport.audited(tool: "control_device", arguments: arguments, characteristic: action) {
            if SecureControl.actionNames.contains(action.lowercased()) {
                throw secureRefusal("'\(action)' is an action for locks, garage doors, doors and security systems")
            }
            let (accessory, service) = try resolve(arguments)
            if HAPCatalogue.secureServiceUUIDs.contains(HAPUUID.normalize(service.serviceType)) {
                throw secureRefusal("'\(accessory.name)' is a lock, garage door, door or security system")
            }
            let outcome: [String: Any] = await withCheckedContinuation { continuation in
                homeKit.controlDevice(accessory: accessory, service: service, action: action, value: value) {
                    continuation.resume(returning: $0)
                }
            }
            guard outcome["success"] as? Bool == true else {
                // Not an MCPToolError, so the change log records it as attempted and failed.
                throw NSError(domain: "AppleHomeMCP", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: outcome["error"] as? String ?? "Control failed"])
            }
            var result = outcome
            result["id"] = accessory.uniqueIdentifier.uuidString
            result["device"] = accessory.name
            result["service"] = service.name
            result["requested"] = value
            return result
        }
        return ["success": true, "action": action, "newState": result, "error": NSNull()]
    }

    private static func secureRefusal(_ reason: String) -> MCPToolError {
        MCPToolError("\(reason). Use \(SecureControl.toolName).",
                     extra: ["riskTier": RiskTier.secure.rawValue, "useTool": SecureControl.toolName])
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
