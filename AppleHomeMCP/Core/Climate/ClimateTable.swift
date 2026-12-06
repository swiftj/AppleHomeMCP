import Foundation

/// Which characteristics express a climate concept on each of the four service types.
/// This is the only place the climate core spells out a mode's raw values.
enum ClimateTable {
    typealias ModeRow = (mode: ClimateMode, writes: [(characteristic: String, value: Int)])

    /// The writes that put a service into a mode, in the order to send them. `off`
    /// comes first so that reading a mode back finds it before the modes that share
    /// a target state with it.
    static func modes(for kind: ClimateKind) -> [ModeRow] {
        switch kind {
        case .thermostat:
            return [
                (.off, [("TargetHeatingCoolingState", 0)]),
                (.heat, [("TargetHeatingCoolingState", 1)]),
                (.cool, [("TargetHeatingCoolingState", 2)]),
                (.auto, [("TargetHeatingCoolingState", 3)])
            ]
        case .heaterCooler:
            return [
                (.off, [("Active", 0)]),
                (.auto, [("Active", 1), ("TargetHeaterCoolerState", 0)]),
                (.heat, [("Active", 1), ("TargetHeaterCoolerState", 1)]),
                (.cool, [("Active", 1), ("TargetHeaterCoolerState", 2)])
            ]
        case .humidifierDehumidifier:
            return [
                (.off, [("Active", 0)]),
                (.auto, [("Active", 1), ("TargetHumidifierDehumidifierState", 0)]),
                (.humidify, [("Active", 1), ("TargetHumidifierDehumidifierState", 1)]),
                (.dehumidify, [("Active", 1), ("TargetHumidifierDehumidifierState", 2)])
            ]
        case .airPurifier:
            return [
                (.off, [("Active", 0)]),
                (.manual, [("Active", 1), ("TargetAirPurifierState", 0)]),
                (.auto, [("Active", 1), ("TargetAirPurifierState", 1)])
            ]
        }
    }

    /// The characteristic that holds the mode asked for, whether or not the device is active.
    static func targetState(for kind: ClimateKind) -> String {
        switch kind {
        case .thermostat: return "TargetHeatingCoolingState"
        case .heaterCooler: return "TargetHeaterCoolerState"
        case .humidifierDehumidifier: return "TargetHumidifierDehumidifierState"
        case .airPurifier: return "TargetAirPurifierState"
        }
    }

    /// The characteristic that says what the device is doing right now.
    static func currentState(for kind: ClimateKind) -> String {
        switch kind {
        case .thermostat: return "CurrentHeatingCoolingState"
        case .heaterCooler: return "CurrentHeaterCoolerState"
        case .humidifierDehumidifier: return "CurrentHumidifierDehumidifierState"
        case .airPurifier: return "CurrentAirPurifierState"
        }
    }

    /// A thermostat reports `off`, `heat`, `cool` for what it is doing; the other three
    /// services say `idle`, `heating`, `cooling`. One vocabulary for all of them.
    static let thermostatActivity: [Int: String] = [0: "idle", 1: "heating", 2: "cooling"]

    /// Where a single "target temperature" goes. A thermostat has the characteristic;
    /// a heater-cooler has a setpoint per mode instead. Nil for a mode with no single setpoint.
    static func targetTemperature(for kind: ClimateKind, mode: ClimateMode?) -> String? {
        switch kind {
        case .thermostat: return "TargetTemperature"
        case .heaterCooler:
            switch mode {
            case .heat: return "HeatingThresholdTemperature"
            case .cool: return "CoolingThresholdTemperature"
            default: return nil
            }
        case .humidifierDehumidifier, .airPurifier: return nil
        }
    }

    /// Where a single "target humidity" goes, by the same reasoning.
    static func targetHumidity(for kind: ClimateKind, mode: ClimateMode?) -> String? {
        switch kind {
        case .humidifierDehumidifier:
            switch mode {
            case .humidify: return "RelativeHumidityHumidifierThreshold"
            case .dehumidify: return "RelativeHumidityDehumidifierThreshold"
            default: return nil
            }
        case .thermostat, .heaterCooler, .airPurifier: return "TargetRelativeHumidity"
        }
    }

    /// The per-mode setpoints a kind has, for when the mode does not pick one.
    static func setpoints(for kind: ClimateKind, humidity: Bool) -> [String] {
        switch (kind, humidity) {
        case (.heaterCooler, false): return ["HeatingThresholdTemperature", "CoolingThresholdTemperature"]
        case (.humidifierDehumidifier, true): return ["RelativeHumidityHumidifierThreshold", "RelativeHumidityDehumidifierThreshold"]
        default: return []
        }
    }

    /// Everything `state` reads, where the service has it.
    static func readable(for kind: ClimateKind) -> [String] {
        [
            "Active", targetState(for: kind), currentState(for: kind),
            "CurrentTemperature", "TargetTemperature", "HeatingThresholdTemperature", "CoolingThresholdTemperature",
            "TemperatureDisplayUnits", "CurrentRelativeHumidity", "TargetRelativeHumidity",
            "RelativeHumidityHumidifierThreshold", "RelativeHumidityDehumidifierThreshold",
            "RotationSpeed", "SwingMode"
        ]
    }
}
