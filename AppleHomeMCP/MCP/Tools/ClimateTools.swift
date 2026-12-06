import Foundation
import HomeKit

/// Thermostats, heater-coolers, humidifiers and air purifiers (roadmap item 4). The
/// logic is `ClimateControl` in Core/Climate.
enum ClimateTools {
    static var all: [MCPTool] { [getClimateState, setClimate] }

    private static let deviceProperties: [String: Any] = [
        "id": ["type": "string", "description": "The device id from list_devices. Preferred over name."],
        "name": ["type": "string", "description": "The name of the device. Use with room and home if the name is not unique."],
        "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
        "home": ["type": "string", "description": "Home name, to tell apart devices that share a name"],
        "service": ["type": "string", "description": "Service id or name, when the accessory has more than one climate service"]
    ]

    private static func addressed(_ arguments: [String: Any]) -> Bool {
        ["id", "name"].contains { key in
            (arguments[key] as? String).map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        }
    }

    @MainActor
    private static func locate(_ arguments: [String: Any]) throws -> ClimateDevice {
        try ClimateControl.locate(on: ToolSupport.resolve(arguments), service: arguments["service"] as? String)
    }

    /// Every climate service in every home.
    @MainActor
    private static func everyClimateDevice() -> [ClimateDevice] {
        HomeKitManager.shared.deviceResolver().homes.flatMap { home in
            home.accessories.flatMap { accessory in
                accessory.services.compactMap { service -> ClimateDevice? in
                    guard let kind = ClimateKind(service: service) else { return nil }
                    return ClimateDevice(device: ResolvedDevice(home: home, accessory: accessory, service: service),
                                         service: service, kind: kind)
                }
            }
        }
    }

    static let getClimateState = MCPTool(
        name: "get_climate_state",
        description: "The state of a thermostat, heater-cooler, humidifier or air purifier, read fresh: mode, what it is doing now, current and target temperature (Celsius and Fahrenheit), heating and cooling thresholds, humidity, fan speed, swing and display units. With no device given, returns every climate device.",
        inputSchema: ["type": "object", "properties": deviceProperties, "required": [String]()],
        riskTier: .read,
        timeout: 45
    ) { arguments in
        try await ToolSupport.perform {
            if addressed(arguments) {
                return await ClimateControl.state(of: try locate(arguments)).dictionary
            }
            var states: [[String: Any]] = []
            for device in everyClimateDevice() {
                states.append(await ClimateControl.state(of: device).dictionary)
            }
            return ["devices": states, "count": states.count]
        }
    }

    static let setClimate = MCPTool(
        name: "set_climate",
        description: "Change a thermostat, heater-cooler, humidifier or air purifier: any of mode, target temperature, heating and cooling thresholds, target humidity, fan speed and swing. Only the fields given are written, each is read back, and a field the device does not have is listed as missing. Values are checked against the device's own range and step first; one invalid value stops the whole call. With dry_run, returns the planned writes without sending anything.",
        inputSchema: [
            "type": "object",
            "properties": deviceProperties.merging([
                "mode": ["type": "string", "enum": ClimateMode.allCases.map(\.rawValue),
                         "description": "off, heat, cool or auto; humidify, dehumidify or auto on a humidifier; manual or auto on an air purifier"],
                "target_temperature": ["type": "number", "description": "The temperature to hold"],
                "heating_threshold": ["type": "number", "description": "In auto mode, heat below this temperature"],
                "cooling_threshold": ["type": "number", "description": "In auto mode, cool above this temperature"],
                "unit": ["type": "string", "enum": ["celsius", "fahrenheit"],
                         "description": "The unit of the temperatures given. Defaults to the unit the device displays."],
                "target_humidity": ["type": "number", "description": "Percent, 0 to 100"],
                "fan_speed": ["type": "number", "description": "Percent, 0 to 100"],
                "swing": ["type": "boolean", "description": "Turn oscillation on or off"],
                "dry_run": ["type": "boolean", "description": "Plan only; change nothing"]
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .control,
        timeout: 60
    ) { arguments in
        let dryRun = (arguments["dry_run"] as? NSNumber)?.boolValue ?? false
        do {
            let result: [String: Any] = try await MainActor.run { () throws -> ClimatePlan in
                try ClimateControl.plan(set: try ClimateRequest(arguments: arguments), on: try locate(arguments))
            }.run(dryRun: dryRun)
            if !dryRun {
                ToolSupport.recordFields(tool: "set_climate", result: result)
                log("  -> Climate set on '\(result["name"] as? String ?? "")'")
            }
            return result
        } catch {
            let translated = ToolSupport.toolError(error)
            if !dryRun {
                ToolSupport.recordRefusal(tool: "set_climate", arguments: arguments, error: translated.message)
            }
            throw translated
        }
    }
}

private extension ClimatePlan {
    @MainActor
    func run(dryRun: Bool) async -> [String: Any] {
        if dryRun {
            var dict = dictionary
            dict["dryRun"] = true
            return dict
        }
        var dict = await ClimateControl.execute(self).dictionary
        dict["dryRun"] = false
        return dict
    }
}
