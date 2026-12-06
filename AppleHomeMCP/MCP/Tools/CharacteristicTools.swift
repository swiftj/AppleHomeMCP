import Foundation
import HomeKit

/// Generic access to any characteristic of any accessory (roadmap item 6).
/// The logic lives in `CharacteristicAccess` (Core); these tools resolve the
/// device and translate errors.
enum CharacteristicTools {
    static var all: [MCPTool] {
        [getAccessory, readCharacteristic, writeCharacteristic]
    }

    private static let deviceProperties: [String: Any] = [
        "id": ["type": "string", "description": "The device id from list_devices (accessory UUID, or a service UUID). Preferred over name."],
        "name": ["type": "string", "description": "The name of the device. Use with room and home if the name is not unique."],
        "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
        "home": ["type": "string", "description": "Home name, to tell apart devices that share a name"]
    ]

    private static let serviceProperty: [String: Any] = [
        "type": "string",
        "description": "Service id, name or type (such as Lightbulb), when the accessory has the characteristic on more than one service"
    ]

    @MainActor
    private static func resolve(_ arguments: [String: Any]) throws -> ResolvedDevice {
        // `service` is matched against every service here, not only the controllable ones.
        var addressing = arguments
        addressing.removeValue(forKey: "service")
        return try HomeKitManager.shared.deviceResolver().resolve(DeviceSelector(arguments: addressing))
    }

    /// Runs `body` on the main actor and turns core errors into tool errors.
    private static func perform<T>(_ body: @MainActor () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as AddressingError {
            throw MCPToolError(error.message, extra: error.fields)
        } catch let error as CharacteristicError {
            throw MCPToolError(error.message, extra: error.fields)
        } catch let error as MCPToolError {
            throw error
        } catch {
            throw MCPToolError(error.localizedDescription)
        }
    }

    static let getAccessory = MCPTool(
        name: "get_accessory",
        description: "One accessory in full: every service and characteristic with its value read from the device, format, unit, range, step, valid values and whether it is readable, writable and notifying, plus manufacturer, model and firmware. Address it by id, or by name with optional room and home. Values that could not be read are the cached ones, marked cached.",
        inputSchema: ["type": "object", "properties": deviceProperties, "required": [String]()],
        riskTier: .read,
        timeout: 20
    ) { arguments in
        let described = try await perform { await CharacteristicAccess.describeFresh(try resolve(arguments)) }
        log("  -> Described '\(described["name"] as? String ?? "")'")
        return described
    }

    static let readCharacteristic = MCPTool(
        name: "read_characteristic",
        description: "Read one or more characteristics fresh from the device, by catalogue name (such as Brightness) or UUID. If the device cannot be reached, the cached value is returned and marked cached.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "characteristic": ["type": "string", "description": "A characteristic name or UUID"],
                "characteristics": ["type": "array", "items": ["type": "string"], "description": "Several characteristic names or UUIDs"],
                "service": serviceProperty
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .read,
        timeout: 20
    ) { arguments in
        var queries = arguments["characteristics"] as? [String] ?? []
        if let single = arguments["characteristic"] as? String { queries.insert(single, at: 0) }
        guard !queries.isEmpty else {
            throw MCPToolError("Pass 'characteristic' or 'characteristics'. get_accessory lists what a device has.")
        }
        let service = arguments["service"] as? String
        return try await perform {
            let device = try resolve(arguments)
            let results = await CharacteristicAccess.read(queries, on: device, service: service)
            return ["device": device.accessory.name, "id": device.accessory.id,
                    "reachable": device.accessory.isReachable, "characteristics": results]
        }
    }

    static let writeCharacteristic = MCPTool(
        name: "write_characteristic",
        description: "Write one characteristic after validating the value against the device's own format, range, step and valid values; returns the previous, requested and read-back values. Booleans accept true, 1 or \"on\"; enums accept their label. Locks, garage doors, doors and security systems are refused.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "characteristic": ["type": "string", "description": "The characteristic name (such as Brightness) or UUID"],
                "value": ["description": "The value to write"],
                "service": serviceProperty
            ]) { current, _ in current },
            "required": ["characteristic", "value"]
        ],
        riskTier: .control,
        timeout: 30
    ) { arguments in
        guard let characteristic = arguments["characteristic"] as? String else {
            throw MCPToolError("Missing 'characteristic'")
        }
        let value = arguments["value"]
        let service = arguments["service"] as? String
        let result = try await perform {
            try await CharacteristicAccess.write(characteristic, value: value, on: try resolve(arguments), service: service)
        }
        log("  -> Wrote \(characteristic) on '\(result["device"] as? String ?? "")'")
        return result
    }
}
