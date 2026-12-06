import Foundation

/// The climate service of one accessory.
struct ClimateDevice {
    /// The accessory, addressed down to its climate service.
    let device: ResolvedDevice
    let service: ServiceModel
    let kind: ClimateKind

    func characteristic(_ name: String) -> CharacteristicModel? {
        guard let uuid = HAPCatalogue.characteristic(named: name)?.uuid else { return nil }
        return service.characteristics.first { HAPUUID.normalize($0.typeUUID).uppercased() == uuid }
    }

    func has(_ name: String) -> Bool { characteristic(name) != nil }

    /// The last value HomeKit saw, as a whole number.
    func cachedInt(_ name: String) -> Int? {
        (characteristic(name)?.value as? NSNumber).flatMap { Int(exactly: $0.doubleValue.rounded()) }
    }

    /// The unit the device shows, which is what a caller means when it gives none.
    /// Celsius when the device does not say.
    var displayUnit: ClimateUnit {
        cachedInt("TemperatureDisplayUnits") == 1 ? .fahrenheit : .celsius
    }

    var summary: [String: Any] {
        var dict: [String: Any] = [
            "id": device.accessory.id,
            "name": device.accessory.name,
            "home": device.home.name,
            "reachable": device.accessory.isReachable,
            "service": service.name,
            "serviceId": service.id,
            "type": HAPCatalogue.deviceType(forServiceUUID: service.typeUUID)
        ]
        if let room = device.room { dict["room"] = room.name }
        return dict
    }
}

/// What a climate device is set to and doing. A field the device lacks is nil and
/// left out of `dictionary`.
struct ClimateState {
    let device: [String: Any]
    let kind: ClimateKind
    var mode: ClimateMode?
    /// `idle`, `heating`, `cooling`, `inactive`, `humidifying`, `dehumidifying`, `purifying_air`.
    var activity: String?
    var currentTemperature: ClimateTemperature?
    var targetTemperature: ClimateTemperature?
    var heatingThreshold: ClimateTemperature?
    var coolingThreshold: ClimateTemperature?
    var currentHumidity: Double?
    var targetHumidity: Double?
    var humidifierThreshold: Double?
    var dehumidifierThreshold: Double?
    var fanSpeed: Double?
    var swing: Bool?
    /// Nil when the device has no display-unit setting.
    var displayUnits: ClimateUnit?
    /// True when at least one value is HomeKit's cached one rather than a fresh read.
    var cached = false

    var dictionary: [String: Any] {
        var dict = device
        dict["cached"] = cached
        if let mode { dict["mode"] = mode.rawValue }
        if let activity { dict["activity"] = activity }
        if let currentTemperature { dict["currentTemperature"] = currentTemperature.dictionary }
        if let targetTemperature { dict["targetTemperature"] = targetTemperature.dictionary }
        if let heatingThreshold { dict["heatingThreshold"] = heatingThreshold.dictionary }
        if let coolingThreshold { dict["coolingThreshold"] = coolingThreshold.dictionary }
        if let currentHumidity { dict["currentHumidity"] = currentHumidity }
        if let targetHumidity { dict["targetHumidity"] = targetHumidity }
        if let humidifierThreshold { dict["humidifierThreshold"] = humidifierThreshold }
        if let dehumidifierThreshold { dict["dehumidifierThreshold"] = dehumidifierThreshold }
        if let fanSpeed { dict["fanSpeed"] = fanSpeed }
        if let swing { dict["swing"] = swing }
        if let displayUnits { dict["displayUnits"] = displayUnits.rawValue }
        return dict
    }
}

/// The writes a `set_climate` call comes to, validated, with the fields that could not be honoured.
struct ClimatePlan {
    struct Write {
        /// The request field this came from: `mode`, `target_temperature`, `heating_threshold`,
        /// `cooling_threshold`, `target_humidity`, `fan_speed` or `swing`.
        let field: String
        let characteristic: String
        /// The value to hand to the characteristic, already coerced and range-checked.
        let value: Any
        let json: Any
        /// For temperatures: `celsius`, `fahrenheit`, the `requested` number and its
        /// `unit`, and `rounded` when the value was moved to the device's step.
        let detail: [String: Any]

        var dictionary: [String: Any] {
            detail.merging(["field": field, "characteristic": characteristic, "value": json]) { _, new in new }
        }
    }

    /// A field that was passed but that the device has no characteristic for.
    struct Missing: Equatable {
        let field: String
        let reason: String

        var dictionary: [String: Any] { ["field": field, "reason": reason] }
    }

    let target: ClimateDevice
    let writes: [Write]
    let missing: [Missing]
    /// The unit the request's temperatures were read in.
    let unit: ClimateUnit

    var dictionary: [String: Any] {
        var dict = target.summary
        dict["unit"] = unit.rawValue
        dict["writes"] = writes.map(\.dictionary)
        dict["missing"] = missing.map(\.dictionary)
        return dict
    }
}

/// What executing a plan did, field by field.
struct ClimateResult {
    struct Field {
        let field: String
        let characteristic: String
        let succeeded: Bool
        /// `previous`, `requested`, `written`, `readBack` and `confirmed` on success; `error` otherwise.
        let dictionary: [String: Any]
    }

    let device: [String: Any]
    let fields: [Field]
    let missing: [ClimatePlan.Missing]

    var succeeded: Int { fields.filter(\.succeeded).count }
    var failed: Int { fields.count - succeeded }

    var dictionary: [String: Any] {
        var dict = device
        dict["fields"] = fields.map(\.dictionary)
        dict["missing"] = missing.map(\.dictionary)
        dict["summary"] = ["succeeded": succeeded, "failed": failed, "missing": missing.count]
        return dict
    }
}

/// The core of `get_climate_state` and `set_climate`, for thermostats, heater-coolers,
/// humidifier-dehumidifiers and air purifiers.
@MainActor
enum ClimateControl {
    // MARK: - Locating

    /// The climate service of `device`.
    ///
    /// - Parameter service: A service id or name, for an accessory with more than one
    ///   climate service. Otherwise the only one, or the primary one, is used.
    /// - Throws: `AddressingError.noControllableService` when the accessory has none,
    ///   `.ambiguousService` when it has several and nothing picks one.
    static func locate(on device: ResolvedDevice, service: String? = nil) throws -> ClimateDevice {
        let found = try DeviceResolver(homes: [device.home])
            .service(of: device, matching: service, acceptableTypes: ClimateKind.serviceUUIDs)
        guard let kind = ClimateKind(service: found) else { throw AddressingError.noControllableService }
        return ClimateDevice(device: ResolvedDevice(home: device.home, accessory: device.accessory, service: found),
                             service: found, kind: kind)
    }

    // MARK: - State

    /// Fresh reads of everything the climate service has. On an unreachable device, or
    /// when a read fails, the cached value is used and `cached` is set.
    static func state(of target: ClimateDevice) async -> ClimateState {
        let names = ClimateTable.readable(for: target.kind).filter {
            target.characteristic($0)?.properties.readable == true
        }
        let rows = await CharacteristicAccess.read(names, on: target.device)

        var values: [String: Double] = [:]
        var cached = false
        for (name, row) in zip(names, rows) {
            if row["cached"] as? Bool == true { cached = true }
            if let number = row["value"] as? NSNumber { values[name] = number.doubleValue }
        }
        func int(_ name: String) -> Int? { values[name].flatMap { Int(exactly: $0.rounded()) } }
        func temperature(_ name: String) -> ClimateTemperature? { values[name].map(ClimateTemperature.init(celsius:)) }

        var state = ClimateState(device: target.summary, kind: target.kind)
        state.cached = cached

        state.mode = ClimateTable.modes(for: target.kind).first { row in
            row.writes.allSatisfy { int($0.characteristic) == $0.value }
        }?.mode

        if let raw = int(ClimateTable.currentState(for: target.kind)) {
            state.activity = target.kind == .thermostat
                ? ClimateTable.thermostatActivity[raw]
                : HAPCatalogue.characteristic(named: ClimateTable.currentState(for: target.kind))?.label(for: raw)
        }

        state.currentTemperature = temperature("CurrentTemperature")
        state.heatingThreshold = temperature("HeatingThresholdTemperature")
        state.coolingThreshold = temperature("CoolingThresholdTemperature")
        if let name = ClimateTable.targetTemperature(for: target.kind, mode: state.mode) {
            state.targetTemperature = temperature(name)
        }

        state.currentHumidity = values["CurrentRelativeHumidity"]
        state.targetHumidity = values["TargetRelativeHumidity"]
        state.humidifierThreshold = values["RelativeHumidityHumidifierThreshold"]
        state.dehumidifierThreshold = values["RelativeHumidityDehumidifierThreshold"]
        state.fanSpeed = values["RotationSpeed"]
        state.swing = int("SwingMode").map { $0 == 1 }
        state.displayUnits = int("TemperatureDisplayUnits").map { $0 == 1 ? .fahrenheit : .celsius }
        return state
    }

    // MARK: - Planning

    /// Works out the writes for the fields that were passed. Nothing is sent.
    ///
    /// A field the device has no characteristic for is listed in `missing` and the rest
    /// still plan. A value the device or the safe range rejects throws, so a call with
    /// one bad value writes nothing at all.
    ///
    /// - Parameter safeRange: Applied to the target temperature and both thresholds,
    ///   in Celsius, after unit conversion.
    static func plan(set request: ClimateRequest, on target: ClimateDevice,
                     safeRange: ClimateSafeRange? = nil) throws -> ClimatePlan {
        guard !request.isEmpty else { throw ClimateError.nothingToSet }
        let unit = request.unit ?? target.displayUnit
        let serviceName = target.kind.serviceName
        var writes: [ClimatePlan.Write] = []
        var missing: [ClimatePlan.Missing] = []

        func lacks(_ field: String, _ characteristic: String) {
            missing.append(.init(field: field, reason: "This \(serviceName) has no \(characteristic) characteristic"))
        }

        /// Validates one value against the characteristic's own metadata.
        func checked(_ field: String, _ name: String, _ value: Any, detail: [String: Any] = [:]) throws -> ClimatePlan.Write? {
            do {
                let located = try CharacteristicAccess.locate(name, on: target.device)
                guard located.characteristic.properties.writable else {
                    missing.append(.init(field: field, reason: "\(name) is read-only on this \(serviceName)"))
                    return nil
                }
                guard let kind = located.kind else {
                    throw CharacteristicError.unsupportedFormat(name: name, format: "unknown")
                }
                let coerced = try CharacteristicValue.coerce(value, name: name, kind: kind,
                                                             metadata: located.characteristic.metadata, catalogue: located.entry)
                return ClimatePlan.Write(field: field, characteristic: located.name, value: coerced,
                                         json: CharacteristicValue.json(coerced, kind: kind), detail: detail)
            } catch let error as CharacteristicError {
                if case .invalidValue(_, let reason, let fields) = error {
                    throw ClimateError.invalidValue(field: field, reason: reason, fields: fields)
                }
                throw ClimateError.invalidValue(field: field, reason: error.message, fields: error.fields)
            }
        }

        // Mode first: a device that is off may ignore a setpoint.
        if let mode = request.mode {
            let rows = ClimateTable.modes(for: target.kind)
            guard let row = rows.first(where: { $0.mode == mode }) else {
                throw ClimateError.unsupportedMode(mode: mode.rawValue, service: serviceName,
                                                   available: rows.map(\.mode.rawValue))
            }
            for (name, value) in row.writes {
                guard target.has(name) else { lacks("mode", name); continue }
                if let write = try checked("mode", name, value) { writes.append(write) }
            }
        }

        // The mode the setpoints are for: the one being set, else the one the device holds.
        let setpointMode: ClimateMode? = {
            if let mode = request.mode, mode != .off { return mode }
            let state = ClimateTable.targetState(for: target.kind)
            guard let raw = target.cachedInt(state) else { return nil }
            return ClimateTable.modes(for: target.kind).first { row in
                row.mode != .off && row.writes.contains { $0.characteristic == state && $0.value == raw }
            }?.mode
        }()

        /// The characteristic a single setpoint goes to, or nil with the reason recorded.
        func setpoint(_ field: String, humidity: Bool) -> String? {
            let direct = humidity ? ClimateTable.targetHumidity(for: target.kind, mode: setpointMode)
                                  : ClimateTable.targetTemperature(for: target.kind, mode: setpointMode)
            if let direct {
                if target.has(direct) { return direct }
                lacks(field, direct)
                return nil
            }
            let present = ClimateTable.setpoints(for: target.kind, humidity: humidity).filter(target.has)
            if present.count == 1 { return present[0] }
            if present.count > 1 {
                missing.append(.init(field: field, reason: "This \(serviceName) has a setpoint per mode and its mode does not pick one. Set the thresholds instead"))
            } else {
                missing.append(.init(field: field, reason: "A \(serviceName) has no target \(humidity ? "humidity" : "temperature")"))
            }
            return nil
        }

        func temperature(_ field: String, _ name: String, _ input: Double) throws {
            guard let characteristic = target.characteristic(name) else { lacks(field, name); return }
            let metadata = characteristic.metadata
            var celsius = unit == .fahrenheit ? ClimateUnit.celsius(fromFahrenheit: input) : input

            // A Fahrenheit value almost never lands on a Celsius step, so it is allowed
            // half a step of slack here and is checked again once rounded.
            let slack = unit == .fahrenheit ? (metadata?.step ?? 0.1) / 2 : 0
            if let safeRange, celsius < safeRange.minimumCelsius - slack || celsius > safeRange.maximumCelsius + slack {
                throw ClimateError.outsideSafeRange(field: field, value: celsius, range: safeRange, unit: unit)
            }

            var detail: [String: Any] = ["requested": input, "unit": unit.rawValue]
            var write: ClimatePlan.Write?
            if unit == .fahrenheit, (metadata?.step ?? 0) <= 0 {
                celsius = (celsius * 10).rounded() / 10   // HAP's default step for temperatures
            }
            do {
                write = try checked(field, name, celsius)
            } catch ClimateError.invalidValue(_, _, let fields) where unit == .fahrenheit {
                // In range but off the step: take the nearest step rather than refuse.
                let inRange = (metadata?.minimum.map { celsius >= $0 } ?? true) && (metadata?.maximum.map { celsius <= $0 } ?? true)
                guard inRange, let nearest = (fields["nearest"] as? NSNumber)?.doubleValue else {
                    throw ClimateError.invalidValue(field: field, reason: Self.reason(for: celsius, fields: fields), fields: fields)
                }
                celsius = nearest
                detail["rounded"] = true
                write = try checked(field, name, nearest)
            }
            guard let planned = write else { return }

            if let safeRange, !safeRange.contains(celsius) {
                throw ClimateError.outsideSafeRange(field: field, value: celsius, range: safeRange, unit: unit)
            }
            detail.merge(ClimateTemperature(celsius: celsius).dictionary) { _, new in new }
            writes.append(ClimatePlan.Write(field: field, characteristic: planned.characteristic, value: planned.value,
                                            json: planned.json, detail: detail))
        }

        func plain(_ field: String, _ name: String, _ value: Any) throws {
            guard target.has(name) else { lacks(field, name); return }
            if let write = try checked(field, name, value) { writes.append(write) }
        }

        if let value = request.targetTemperature, let name = setpoint("target_temperature", humidity: false) {
            let explicit = (name == "HeatingThresholdTemperature" && request.heatingThreshold != nil)
                || (name == "CoolingThresholdTemperature" && request.coolingThreshold != nil)
            if explicit {
                missing.append(.init(field: "target_temperature", reason: "\(name) is also set by its threshold field in this call, which takes precedence"))
            } else {
                try temperature("target_temperature", name, value)
            }
        }
        if let value = request.heatingThreshold {
            try temperature("heating_threshold", "HeatingThresholdTemperature", value)
        }
        if let value = request.coolingThreshold {
            try temperature("cooling_threshold", "CoolingThresholdTemperature", value)
        }
        if let value = request.targetHumidity, let name = setpoint("target_humidity", humidity: true) {
            try plain("target_humidity", name, value)
        }
        if let value = request.fanSpeed {
            try plain("fan_speed", "RotationSpeed", value)
        }
        if let value = request.swing {
            try plain("swing", "SwingMode", value)
        }

        return ClimatePlan(target: target, writes: writes, missing: missing, unit: unit)
    }

    /// The device-range message for a Fahrenheit value that could not be rounded into range.
    private static func reason(for celsius: Double, fields: [String: Any]) -> String {
        let value = ClimateTemperature(celsius: celsius)
        let minimum = (fields["minimum"] as? NSNumber).map { ClimateTemperature(celsius: $0.doubleValue) }
        let maximum = (fields["maximum"] as? NSNumber).map { ClimateTemperature(celsius: $0.doubleValue) }
        switch (minimum, maximum) {
        case let (min?, max?):
            return "\(value.fahrenheit) °F (\(value.celsius) °C) is outside the valid range \(min.fahrenheit) to \(max.fahrenheit) °F (\(min.celsius) to \(max.celsius) °C)"
        default:
            return "\(value.fahrenheit) °F (\(value.celsius) °C) is not a value this device accepts"
        }
    }

    // MARK: - Executing

    /// Sends the planned writes one after another, in plan order. A failed write is
    /// reported in its field's entry and the remaining fields are still sent.
    static func execute(_ plan: ClimatePlan) async -> ClimateResult {
        var fields: [ClimateResult.Field] = []
        for write in plan.writes {
            var entry = write.detail
            entry["field"] = write.field
            entry["characteristic"] = write.characteristic
            do {
                let done = try await CharacteristicAccess.write(write.characteristic, value: write.value, on: plan.target.device)
                for key in ["previous", "readBack", "confirmed", "label"] {
                    if let value = done[key] { entry[key] = value }
                }
                // `requested` is the number as the caller gave it (a temperature may be
                // Fahrenheit); `written` is what went to the characteristic.
                entry["written"] = done["requested"] ?? write.json
                if entry["requested"] == nil { entry["requested"] = entry["written"] }
                entry["success"] = true
                fields.append(.init(field: write.field, characteristic: write.characteristic, succeeded: true, dictionary: entry))
            } catch {
                let described = (error as? CharacteristicError).map { ($0.message, $0.fields) } ?? (error.localizedDescription, [:])
                entry.merge(described.1) { current, _ in current }
                entry["success"] = false
                entry["error"] = described.0
                fields.append(.init(field: write.field, characteristic: write.characteristic, succeeded: false, dictionary: entry))
            }
        }
        return ClimateResult(device: plan.target.summary, fields: fields, missing: plan.missing)
    }

    /// Plans and executes in one step, as the tool result body.
    static func set(_ request: ClimateRequest, on target: ClimateDevice,
                    safeRange: ClimateSafeRange? = nil) async throws -> [String: Any] {
        await execute(try plan(set: request, on: target, safeRange: safeRange)).dictionary
    }
}
