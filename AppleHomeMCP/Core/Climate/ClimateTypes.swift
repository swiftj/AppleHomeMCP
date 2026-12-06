import Foundation

/// The unit a temperature is given or shown in. HomeKit itself always stores Celsius.
enum ClimateUnit: String, Equatable {
    case celsius
    case fahrenheit

    /// Accepts "celsius", "c", "°C", "fahrenheit", "f", "°F" in any case.
    init?(argument: String) {
        switch argument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "°", with: "") {
        case "c", "celsius": self = .celsius
        case "f", "fahrenheit": self = .fahrenheit
        default: return nil
        }
    }

    static func celsius(fromFahrenheit value: Double) -> Double { (value - 32) * 5 / 9 }
    static func fahrenheit(fromCelsius value: Double) -> Double { value * 9 / 5 + 32 }
}

/// A temperature in both units. Celsius is what the device holds, rounded to two
/// places to drop float noise; Fahrenheit is rounded to one place.
struct ClimateTemperature: Equatable {
    let celsius: Double
    let fahrenheit: Double

    init(celsius: Double) {
        self.celsius = (celsius * 100).rounded() / 100
        self.fahrenheit = (ClimateUnit.fahrenheit(fromCelsius: celsius) * 10).rounded() / 10
    }

    var dictionary: [String: Any] {
        ["celsius": celsius, "fahrenheit": fahrenheit]
    }
}

/// The four service types the climate tools cover.
enum ClimateKind: String, CaseIterable {
    case thermostat = "Thermostat"
    case heaterCooler = "HeaterCooler"
    case humidifierDehumidifier = "HumidifierDehumidifier"
    case airPurifier = "AirPurifier"

    /// The catalogue service name.
    var serviceName: String { rawValue }

    var serviceUUID: String? { HAPCatalogue.service(named: serviceName)?.uuid }

    /// Type UUIDs of every climate service, from the catalogue.
    static var serviceUUIDs: Set<String> { Set(allCases.compactMap(\.serviceUUID)) }

    init?(service: ServiceModel) {
        let uuid = HAPUUID.normalize(service.typeUUID).uppercased()
        guard let kind = ClimateKind.allCases.first(where: { $0.serviceUUID == uuid }) else { return nil }
        self = kind
    }
}

/// What a climate device can be told to do. `off`, `heat`, `cool` and `auto` are the
/// roadmap's modes; the last three exist because a humidifier or purifier has no
/// heat or cool to offer.
enum ClimateMode: String, CaseIterable {
    case off, heat, cool, auto
    case humidify, dehumidify
    case manual
}

/// A value outside this range is refused before it reaches a thermostat, so a
/// mistyped setpoint cannot ask for 35 °C. Supplied by the caller (the safety settings).
struct ClimateSafeRange: Equatable {
    let minimumCelsius: Double
    let maximumCelsius: Double

    init(minimumCelsius: Double, maximumCelsius: Double) {
        self.minimumCelsius = min(minimumCelsius, maximumCelsius)
        self.maximumCelsius = max(minimumCelsius, maximumCelsius)
    }

    func contains(_ celsius: Double) -> Bool {
        celsius >= minimumCelsius - 0.0001 && celsius <= maximumCelsius + 0.0001
    }
}

/// The fields of a `set_climate` call. Nil means "leave alone".
struct ClimateRequest: Equatable {
    var mode: ClimateMode?
    var targetTemperature: Double?
    var heatingThreshold: Double?
    var coolingThreshold: Double?
    /// Percent, 0 to 100.
    var targetHumidity: Double?
    /// Percent, 0 to 100.
    var fanSpeed: Double?
    var swing: Bool?
    /// The unit of the three temperatures. Nil means the device's display unit.
    var unit: ClimateUnit?

    init(mode: ClimateMode? = nil, targetTemperature: Double? = nil, heatingThreshold: Double? = nil,
         coolingThreshold: Double? = nil, targetHumidity: Double? = nil, fanSpeed: Double? = nil,
         swing: Bool? = nil, unit: ClimateUnit? = nil) {
        self.mode = mode
        self.targetTemperature = targetTemperature
        self.heatingThreshold = heatingThreshold
        self.coolingThreshold = coolingThreshold
        self.targetHumidity = targetHumidity
        self.fanSpeed = fanSpeed
        self.swing = swing
        self.unit = unit
    }

    var isEmpty: Bool {
        mode == nil && targetTemperature == nil && heatingThreshold == nil && coolingThreshold == nil
            && targetHumidity == nil && fanSpeed == nil && swing == nil
    }

    /// Reads `mode`, `target_temperature`, `heating_threshold`, `cooling_threshold`,
    /// `target_humidity`, `fan_speed`, `swing` and `unit`. Missing and null mean absent.
    init(arguments: [String: Any]) throws {
        self.init()
        if let raw = Self.present(arguments["mode"]) {
            guard let text = raw as? String,
                  let mode = ClimateMode(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
                throw ClimateError.invalidArgument(field: "mode", reason: "expected one of \(ClimateMode.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            self.mode = mode
        }
        if let raw = Self.present(arguments["unit"]) {
            guard let text = raw as? String, let unit = ClimateUnit(argument: text) else {
                throw ClimateError.invalidArgument(field: "unit", reason: "expected celsius or fahrenheit")
            }
            self.unit = unit
        }
        targetTemperature = try Self.number("target_temperature", in: arguments)
        heatingThreshold = try Self.number("heating_threshold", in: arguments)
        coolingThreshold = try Self.number("cooling_threshold", in: arguments)
        targetHumidity = try Self.number("target_humidity", in: arguments)
        fanSpeed = try Self.number("fan_speed", in: arguments)
        if let raw = Self.present(arguments["swing"]) {
            guard let number = raw as? NSNumber, MCPJSON.isBoolean(number) else {
                throw ClimateError.invalidArgument(field: "swing", reason: "expected true or false")
            }
            swing = number.boolValue
        }
    }

    private static func present(_ value: Any?) -> Any? {
        guard let value, !(value is NSNull) else { return nil }
        return value
    }

    private static func number(_ field: String, in arguments: [String: Any]) throws -> Double? {
        guard let raw = present(arguments[field]) else { return nil }
        if let number = raw as? NSNumber, !MCPJSON.isBoolean(number), number.doubleValue.isFinite {
            return number.doubleValue
        }
        if let text = raw as? String, let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite {
            return value
        }
        throw ClimateError.invalidArgument(field: field, reason: "expected a number")
    }
}

/// Why a climate call was refused as a whole, before anything was written.
enum ClimateError: Error, LocalizedError {
    /// No field was passed.
    case nothingToSet
    case invalidArgument(field: String, reason: String)
    /// The service type has no such mode (a thermostat cannot `humidify`).
    case unsupportedMode(mode: String, service: String, available: [String])
    /// A temperature outside the caller's safe range. Values are Celsius.
    case outsideSafeRange(field: String, value: Double, range: ClimateSafeRange, unit: ClimateUnit)
    /// The device's own range, step or valid values rejected the value. `fields`
    /// carries `nearest`, `minimum`, `maximum`, `step` or `validValues` where known.
    case invalidValue(field: String, reason: String, fields: [String: Any])

    var message: String {
        switch self {
        case .nothingToSet:
            return "Nothing to set: give at least one of mode, target_temperature, heating_threshold, cooling_threshold, target_humidity, fan_speed or swing"
        case .invalidArgument(let field, let reason):
            return "Invalid '\(field)': \(reason)"
        case .unsupportedMode(let mode, let service, _):
            return "A \(service) has no '\(mode)' mode"
        case .outsideSafeRange(let field, let value, let range, let unit):
            let shown: (Double) -> String = { celsius in
                let temperature = ClimateTemperature(celsius: celsius)
                return unit == .fahrenheit ? "\(temperature.fahrenheit) °F" : "\(temperature.celsius) °C"
            }
            return "\(field) \(shown(value)) is outside the safe range \(shown(range.minimumCelsius)) to \(shown(range.maximumCelsius))"
        case .invalidValue(let field, let reason, _):
            return "Invalid \(field): \(reason)"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .nothingToSet:
            return [:]
        case .invalidArgument(let field, _):
            return ["field": field]
        case .unsupportedMode(_, _, let available):
            return ["field": "mode", "modes": available]
        case .outsideSafeRange(let field, let value, let range, _):
            let minimum = ClimateTemperature(celsius: range.minimumCelsius)
            let maximum = ClimateTemperature(celsius: range.maximumCelsius)
            return [
                "field": field,
                "value": ClimateTemperature(celsius: value).dictionary,
                "safeRange": [
                    "minimum": minimum.celsius, "maximum": maximum.celsius, "unit": ClimateUnit.celsius.rawValue,
                    "minimumFahrenheit": minimum.fahrenheit, "maximumFahrenheit": maximum.fahrenheit
                ] as [String: Any]
            ]
        case .invalidValue(let field, _, let fields):
            return fields.merging(["field": field]) { _, new in new }
        }
    }

    var errorDescription: String? { message }
}
