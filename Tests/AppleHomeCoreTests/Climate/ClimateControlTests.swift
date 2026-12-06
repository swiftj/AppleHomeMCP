import XCTest
@testable import AppleHomeCore

@MainActor
final class ClimateControlTests: XCTestCase {
    private struct Boom: Error {}

    override func setUp() {
        super.setUp()
        CharacteristicAccess.readBackDelay = 0
    }

    // MARK: Fakes

    private func c(_ name: String, _ value: Any?, writable: Bool = true, _ metadata: CharacteristicMetadata) -> FakeCharacteristic {
        FakeCharacteristic(HAPCatalogue.characteristic(named: name)!.uuid, value: value,
                           properties: .init(readable: true, writable: writable, notifying: true), metadata: metadata)
    }

    private func setpoint(_ name: String, _ value: Double) -> FakeCharacteristic {
        c(name, value, .init(format: "float", units: "celsius", minimum: 10, maximum: 38, step: 0.5))
    }

    private func device(_ name: String, service type: String, _ characteristics: [FakeCharacteristic],
                        reachable: Bool = true) -> ResolvedDevice {
        let room = FakeRoom("Lounge")
        let service = FakeService(name, type: HAPCatalogue.service(named: type)!.uuid, isPrimary: true, characteristics: characteristics)
        let accessory = FakeAccessory(name, room: room, isReachable: reachable, services: [.info(), service])
        return ResolvedDevice(home: FakeHome("Home", rooms: [room], accessories: [accessory]), accessory: accessory, service: nil)
    }

    private struct Thermostat {
        let target: FakeCharacteristic
        let mode: FakeCharacteristic
        let heating: FakeCharacteristic
        let cooling: FakeCharacteristic
        let units: FakeCharacteristic
        let device: ClimateDevice
    }

    private func thermostat(fahrenheit: Bool = false, reachable: Bool = true) throws -> Thermostat {
        let target = setpoint("TargetTemperature", 20)
        let mode = c("TargetHeatingCoolingState", 1, .init(format: "uint8", validValues: [0, 1, 2, 3]))
        let heating = setpoint("HeatingThresholdTemperature", 18)
        let cooling = setpoint("CoolingThresholdTemperature", 25)
        let units = c("TemperatureDisplayUnits", fahrenheit ? 1 : 0, .init(format: "uint8"))
        let resolved = device("Hallway", service: "Thermostat", [
            c("CurrentTemperature", 21.5, writable: false, .init(format: "float", units: "celsius")),
            target, mode,
            c("CurrentHeatingCoolingState", 1, writable: false, .init(format: "uint8")),
            heating, cooling, units,
            c("CurrentRelativeHumidity", 45.0, writable: false, .init(format: "float", units: "percentage"))
        ], reachable: reachable)
        return Thermostat(target: target, mode: mode, heating: heating, cooling: cooling, units: units,
                          device: try ClimateControl.locate(on: resolved))
    }

    private struct HeaterCooler {
        let active: FakeCharacteristic
        let mode: FakeCharacteristic
        let heating: FakeCharacteristic
        let cooling: FakeCharacteristic
        let speed: FakeCharacteristic
        let swing: FakeCharacteristic
        let device: ClimateDevice
    }

    private func heaterCooler(active: Int = 1, mode: Int = 2) throws -> HeaterCooler {
        let activeC = c("Active", active, .init(format: "uint8"))
        let modeC = c("TargetHeaterCoolerState", mode, .init(format: "uint8"))
        let heating = setpoint("HeatingThresholdTemperature", 19)
        let cooling = setpoint("CoolingThresholdTemperature", 24)
        let speed = c("RotationSpeed", 50.0, .init(format: "float", units: "percentage", minimum: 0, maximum: 100, step: 25))
        let swing = c("SwingMode", 0, .init(format: "uint8"))
        let resolved = device("AC", service: "HeaterCooler", [
            activeC, modeC,
            c("CurrentHeaterCoolerState", 3, writable: false, .init(format: "uint8")),
            c("CurrentTemperature", 26.0, writable: false, .init(format: "float", units: "celsius")),
            heating, cooling, speed, swing
        ])
        return HeaterCooler(active: activeC, mode: modeC, heating: heating, cooling: cooling, speed: speed, swing: swing,
                            device: try ClimateControl.locate(on: resolved))
    }

    private func refusal(_ body: () throws -> ClimatePlan) -> ClimateError? {
        do { _ = try body(); return nil } catch { return error as? ClimateError }
    }

    // MARK: Locating

    func testLocateFindsTheClimateServiceOfEachKind() throws {
        XCTAssertEqual(try thermostat().device.kind, .thermostat)
        XCTAssertEqual(try heaterCooler().device.kind, .heaterCooler)
        XCTAssertEqual(try ClimateControl.locate(on: device("Mist", service: "HumidifierDehumidifier", [])).kind, .humidifierDehumidifier)
        XCTAssertEqual(try ClimateControl.locate(on: device("Air", service: "AirPurifier", [])).kind, .airPurifier)
        XCTAssertEqual(ClimateKind.serviceUUIDs.count, 4)

        let lamp = device("Lamp", service: "Lightbulb", [])
        XCTAssertThrowsError(try ClimateControl.locate(on: lamp)) {
            XCTAssertEqual($0 as? AddressingError, .noControllableService)
        }
    }

    // MARK: State

    func testThermostatStateReportsBothUnits() async throws {
        let thermostat = try thermostat(fahrenheit: true)
        let state = await ClimateControl.state(of: thermostat.device)

        XCTAssertEqual(state.mode, .heat)
        XCTAssertEqual(state.activity, "heating")
        XCTAssertEqual(state.currentTemperature, ClimateTemperature(celsius: 21.5))
        XCTAssertEqual(state.currentTemperature?.fahrenheit, 70.7)
        XCTAssertEqual(state.targetTemperature?.celsius, 20)
        XCTAssertEqual(state.targetTemperature?.fahrenheit, 68)
        XCTAssertEqual(state.heatingThreshold?.celsius, 18)
        XCTAssertEqual(state.coolingThreshold?.fahrenheit, 77)
        XCTAssertEqual(state.currentHumidity, 45)
        XCTAssertEqual(state.displayUnits, .fahrenheit)
        XCTAssertNil(state.fanSpeed)
        XCTAssertNil(state.swing)
        XCTAssertFalse(state.cached)

        let dict = state.dictionary
        XCTAssertTrue(JSONSerialization.isValidJSONObject(dict))
        XCTAssertEqual(dict["name"] as? String, "Hallway")
        XCTAssertEqual(dict["type"] as? String, "thermostat")
        XCTAssertEqual(dict["mode"] as? String, "heat")
        XCTAssertEqual((dict["targetTemperature"] as? [String: Double])?["fahrenheit"], 68)
        XCTAssertNil(dict["fanSpeed"])
    }

    func testHeaterCoolerStateDerivesModeAndSetpoint() async throws {
        let cooling = await ClimateControl.state(of: try heaterCooler(active: 1, mode: 2).device)
        XCTAssertEqual(cooling.mode, .cool)
        XCTAssertEqual(cooling.activity, "cooling")
        XCTAssertEqual(cooling.targetTemperature?.celsius, 24)
        XCTAssertEqual(cooling.fanSpeed, 50)
        XCTAssertEqual(cooling.swing, false)
        XCTAssertNil(cooling.displayUnits)

        let off = await ClimateControl.state(of: try heaterCooler(active: 0, mode: 2).device)
        XCTAssertEqual(off.mode, .off)
        XCTAssertNil(off.targetTemperature)

        let auto = await ClimateControl.state(of: try heaterCooler(active: 1, mode: 0).device)
        XCTAssertEqual(auto.mode, .auto)
        XCTAssertNil(auto.targetTemperature, "auto has two setpoints, reported as thresholds")
        XCTAssertEqual(auto.heatingThreshold?.celsius, 19)
    }

    func testStateOfUnreachableDeviceIsMarkedCached() async throws {
        let state = await ClimateControl.state(of: try thermostat(reachable: false).device)
        XCTAssertTrue(state.cached)
        XCTAssertEqual(state.targetTemperature?.celsius, 20)
    }

    // MARK: Planning temperatures

    func testFahrenheitIsConvertedAndRoundedToTheStep() async throws {
        let thermostat = try thermostat()

        let exact = try ClimateControl.plan(set: ClimateRequest(targetTemperature: 68, unit: .fahrenheit), on: thermostat.device)
        XCTAssertEqual(exact.writes.map(\.characteristic), ["TargetTemperature"])
        XCTAssertEqual(exact.writes[0].value as? Double, 20)
        XCTAssertNil(exact.writes[0].detail["rounded"])

        // 72 °F is 22.22 °C; the device steps in halves.
        let rounded = try ClimateControl.plan(set: ClimateRequest(targetTemperature: 72, unit: .fahrenheit), on: thermostat.device)
        XCTAssertEqual(rounded.writes[0].value as? Double, 22)
        XCTAssertEqual(rounded.writes[0].detail["rounded"] as? Bool, true)
        XCTAssertEqual(rounded.writes[0].detail["requested"] as? Double, 72)
        XCTAssertEqual(rounded.writes[0].detail["celsius"] as? Double, 22)
        XCTAssertEqual(rounded.writes[0].detail["fahrenheit"] as? Double, 71.6)
        XCTAssertEqual(rounded.unit, .fahrenheit)

        let result = await ClimateControl.execute(rounded)
        XCTAssertEqual(thermostat.target.value as? Double, 22)
        XCTAssertEqual(result.succeeded, 1)
        let field = try XCTUnwrap(result.fields.first?.dictionary)
        XCTAssertEqual(field["field"] as? String, "target_temperature")
        XCTAssertEqual(field["previous"] as? Double, 20)
        XCTAssertEqual(field["requested"] as? Double, 72)
        XCTAssertEqual(field["written"] as? Double, 22)
        XCTAssertEqual(field["readBack"] as? Double, 22)
        XCTAssertEqual(field["confirmed"] as? Bool, true)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result.dictionary))
    }

    func testUnitDefaultsToTheDevicesDisplayUnit() throws {
        let american = try thermostat(fahrenheit: true)
        let plan = try ClimateControl.plan(set: ClimateRequest(targetTemperature: 70), on: american.device)
        XCTAssertEqual(plan.unit, .fahrenheit)
        XCTAssertEqual(plan.writes[0].value as? Double, 21)   // 21.11 °C to the half-degree step

        let metric = try thermostat()
        XCTAssertEqual(try ClimateControl.plan(set: ClimateRequest(targetTemperature: 21), on: metric.device).writes[0].value as? Double, 21)
        // An explicit unit beats the display unit.
        XCTAssertEqual(try ClimateControl.plan(set: ClimateRequest(targetTemperature: 21, unit: .celsius), on: american.device).writes[0].value as? Double, 21)
    }

    func testFahrenheitWithoutAStepRoundsToATenth() throws {
        let target = c("TargetTemperature", 20.0, .init(format: "float", units: "celsius", minimum: 10, maximum: 38))
        let bare = try ClimateControl.locate(on: device("Bare", service: "Thermostat", [target]))
        let plan = try ClimateControl.plan(set: ClimateRequest(targetTemperature: 72, unit: .fahrenheit), on: bare)
        XCTAssertEqual(plan.writes[0].value as? Double, 22.2)
    }

    func testCelsiusStepErrorReturnsTheNearestValidValue() throws {
        let thermostat = try thermostat()
        let error = refusal { try ClimateControl.plan(set: ClimateRequest(targetTemperature: 21.3, unit: .celsius), on: thermostat.device) }
        guard case .invalidValue(let field, _, let fields)? = error else { return XCTFail("expected invalidValue, got \(String(describing: error))") }
        XCTAssertEqual(field, "target_temperature")
        XCTAssertEqual(fields["nearest"] as? Double, 21.5)
        XCTAssertEqual(error?.fields["step"] as? Double, 0.5)
        XCTAssertEqual(error?.fields["field"] as? String, "target_temperature")
    }

    func testDeviceRangeIsEnforcedInEitherUnit() throws {
        let thermostat = try thermostat()
        var error = refusal { try ClimateControl.plan(set: ClimateRequest(targetTemperature: 45, unit: .celsius), on: thermostat.device) }
        guard case .invalidValue(_, _, let fields)? = error else { return XCTFail("expected invalidValue") }
        XCTAssertEqual(fields["maximum"] as? Double, 38)
        XCTAssertEqual(fields["nearest"] as? Double, 38)

        error = refusal { try ClimateControl.plan(set: ClimateRequest(targetTemperature: 120, unit: .fahrenheit), on: thermostat.device) }
        guard case .invalidValue(_, let reason, _)? = error else { return XCTFail("expected invalidValue") }
        XCTAssertTrue(reason.contains("50.0 to 100.4 °F"), reason)
    }

    func testValuesOutsideTheSafeRangeAreRefusedWithTheRange() async throws {
        let thermostat = try thermostat()
        let safe = ClimateSafeRange(minimumCelsius: 16, maximumCelsius: 28)

        var error = refusal { try ClimateControl.plan(set: ClimateRequest(mode: .heat, targetTemperature: 35, unit: .celsius), on: thermostat.device, safeRange: safe) }
        guard case .outsideSafeRange(let field, let value, let range, _)? = error else { return XCTFail("expected outsideSafeRange") }
        XCTAssertEqual(field, "target_temperature")
        XCTAssertEqual(value, 35)
        XCTAssertEqual(range, safe)
        let reported = try XCTUnwrap(error?.fields["safeRange"] as? [String: Any])
        XCTAssertEqual(reported["minimum"] as? Double, 16)
        XCTAssertEqual(reported["maximum"] as? Double, 28)
        XCTAssertEqual(reported["maximumFahrenheit"] as? Double, 82.4)
        XCTAssertEqual(error?.message, "target_temperature 35.0 °C is outside the safe range 16.0 °C to 28.0 °C")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(error?.fields ?? [:]))

        error = refusal { try ClimateControl.plan(set: ClimateRequest(coolingThreshold: 95, unit: .fahrenheit), on: thermostat.device, safeRange: safe) }
        guard case .outsideSafeRange(let coolingField, _, _, .fahrenheit)? = error else { return XCTFail("expected outsideSafeRange") }
        XCTAssertEqual(coolingField, "cooling_threshold")

        error = refusal { try ClimateControl.plan(set: ClimateRequest(heatingThreshold: 12, unit: .celsius), on: thermostat.device, safeRange: safe) }
        guard case .outsideSafeRange? = error else { return XCTFail("expected outsideSafeRange") }

        // The whole call is refused: the mode that came with the bad setpoint is not written either.
        let refused = await { () -> Error? in
            do { _ = try await ClimateControl.set(ClimateRequest(mode: .cool, targetTemperature: 35, unit: .celsius), on: thermostat.device, safeRange: safe); return nil }
            catch { return error }
        }()
        XCTAssertNotNil(refused)
        XCTAssertTrue(thermostat.mode.writes.isEmpty)
        XCTAssertTrue(thermostat.target.writes.isEmpty)

        // The edges are allowed, and so is 82 °F, which rounds to 28 °C from just below.
        XCTAssertNoThrow(try ClimateControl.plan(set: ClimateRequest(targetTemperature: 28, unit: .celsius), on: thermostat.device, safeRange: safe))
        XCTAssertEqual(try ClimateControl.plan(set: ClimateRequest(targetTemperature: 82, unit: .fahrenheit), on: thermostat.device, safeRange: safe).writes[0].value as? Double, 28)
    }

    // MARK: Planning other fields

    func testFieldsTheDeviceLacksAreReportedAndTheRestStillPlan() async throws {
        let thermostat = try thermostat()
        let request = ClimateRequest(mode: .cool, targetTemperature: 23, targetHumidity: 50, fanSpeed: 60, swing: true, unit: .celsius)
        let plan = try ClimateControl.plan(set: request, on: thermostat.device)

        XCTAssertEqual(plan.writes.map(\.field), ["mode", "target_temperature"])
        XCTAssertEqual(plan.missing.map(\.field), ["target_humidity", "fan_speed", "swing"])
        XCTAssertEqual(plan.missing[1].reason, "This Thermostat has no RotationSpeed characteristic")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(plan.dictionary))

        let result = await ClimateControl.execute(plan)
        XCTAssertEqual(thermostat.mode.value as? Int, 2)
        XCTAssertEqual(thermostat.target.value as? Double, 23)
        XCTAssertEqual(result.missing.count, 3)
        XCTAssertEqual(result.dictionary["summary"] as? [String: Int], ["succeeded": 2, "failed": 0, "missing": 3])
        XCTAssertEqual(result.fields[0].dictionary["label"] as? String, "cool")
    }

    func testOnlyFieldsPassedAreWritten() throws {
        let thermostat = try thermostat()
        let plan = try ClimateControl.plan(set: ClimateRequest(heatingThreshold: 17, unit: .celsius), on: thermostat.device)
        XCTAssertEqual(plan.writes.map(\.characteristic), ["HeatingThresholdTemperature"])
        XCTAssertTrue(plan.missing.isEmpty)

        guard case .nothingToSet? = refusal({ try ClimateControl.plan(set: ClimateRequest(unit: .celsius), on: thermostat.device) }) else {
            return XCTFail("expected nothingToSet")
        }
    }

    func testModesMapPerServiceType() throws {
        let thermostat = try thermostat()
        for (mode, raw) in [(ClimateMode.off, 0), (.heat, 1), (.cool, 2), (.auto, 3)] {
            let plan = try ClimateControl.plan(set: ClimateRequest(mode: mode), on: thermostat.device)
            XCTAssertEqual(plan.writes.map(\.characteristic), ["TargetHeatingCoolingState"])
            XCTAssertEqual(plan.writes[0].value as? Int, raw)
        }
        guard case .unsupportedMode(_, _, let available)? = refusal({ try ClimateControl.plan(set: ClimateRequest(mode: .humidify), on: thermostat.device) }) else {
            return XCTFail("expected unsupportedMode")
        }
        XCTAssertEqual(available, ["off", "heat", "cool", "auto"])

        let ac = try heaterCooler()
        let cool = try ClimateControl.plan(set: ClimateRequest(mode: .cool), on: ac.device)
        XCTAssertEqual(cool.writes.map(\.characteristic), ["Active", "TargetHeaterCoolerState"])
        XCTAssertEqual(cool.writes.map { $0.value as? Int }, [1, 2])
        let off = try ClimateControl.plan(set: ClimateRequest(mode: .off), on: ac.device)
        XCTAssertEqual(off.writes.map(\.characteristic), ["Active"])
        XCTAssertEqual(off.writes[0].value as? Int, 0)

        // A thermostat that only heats says so through its valid values.
        let heatOnly = c("TargetHeatingCoolingState", 0, .init(format: "uint8", validValues: [0, 1]))
        let radiator = try ClimateControl.locate(on: device("Radiator", service: "Thermostat", [heatOnly]))
        guard case .invalidValue(let field, _, let fields)? = refusal({ try ClimateControl.plan(set: ClimateRequest(mode: .cool), on: radiator) }) else {
            return XCTFail("expected invalidValue")
        }
        XCTAssertEqual(field, "mode")
        XCTAssertEqual((fields["validValues"] as? [[String: Any]])?.count, 2)
    }

    func testHeaterCoolerTargetTemperatureFollowsTheMode() throws {
        // Cooling now: the setpoint is the cooling threshold.
        let ac = try heaterCooler(active: 1, mode: 2)
        var plan = try ClimateControl.plan(set: ClimateRequest(targetTemperature: 23, unit: .celsius), on: ac.device)
        XCTAssertEqual(plan.writes.map(\.characteristic), ["CoolingThresholdTemperature"])

        // Switching to heat in the same call: the setpoint goes to the heating threshold.
        plan = try ClimateControl.plan(set: ClimateRequest(mode: .heat, targetTemperature: 21, unit: .celsius), on: ac.device)
        XCTAssertEqual(plan.writes.map(\.characteristic), ["Active", "TargetHeaterCoolerState", "HeatingThresholdTemperature"])

        // Auto has two setpoints: a single target is reported, the thresholds work.
        plan = try ClimateControl.plan(set: ClimateRequest(mode: .auto, targetTemperature: 21, heatingThreshold: 19, coolingThreshold: 25, unit: .celsius), on: ac.device)
        XCTAssertEqual(plan.missing.map(\.field), ["target_temperature"])
        XCTAssertEqual(plan.writes.map(\.field), ["mode", "mode", "heating_threshold", "cooling_threshold"])

        // The same characteristic is never planned twice.
        plan = try ClimateControl.plan(set: ClimateRequest(targetTemperature: 23, coolingThreshold: 24.5, unit: .celsius), on: ac.device)
        XCTAssertEqual(plan.writes.map(\.field), ["cooling_threshold"])
        XCTAssertEqual(plan.missing.map(\.field), ["target_temperature"])
    }

    func testFanSpeedAndSwingAreValidatedAndWritten() async throws {
        let ac = try heaterCooler()
        let result = try await ClimateControl.set(ClimateRequest(fanSpeed: 75, swing: true), on: ac.device)
        XCTAssertEqual(ac.speed.value as? Double, 75)
        XCTAssertEqual(ac.swing.value as? Int, 1)
        XCTAssertEqual((result["fields"] as? [[String: Any]])?.map { $0["field"] as? String }, ["fan_speed", "swing"])

        guard case .invalidValue("fan_speed", _, let fields)? = refusal({ try ClimateControl.plan(set: ClimateRequest(fanSpeed: 60), on: ac.device) }) else {
            return XCTFail("expected invalidValue")
        }
        XCTAssertEqual(fields["nearest"] as? Double, 50)
    }

    func testHumidifierAndPurifier() throws {
        let humidifierThreshold = c("RelativeHumidityHumidifierThreshold", 40.0, .init(format: "float", units: "percentage", minimum: 0, maximum: 100, step: 1))
        let dehumidifierThreshold = c("RelativeHumidityDehumidifierThreshold", 60.0, .init(format: "float", units: "percentage", minimum: 0, maximum: 100, step: 1))
        let mist = try ClimateControl.locate(on: device("Mist", service: "HumidifierDehumidifier", [
            c("Active", 1, .init(format: "uint8")),
            c("TargetHumidifierDehumidifierState", 2, .init(format: "uint8")),
            humidifierThreshold, dehumidifierThreshold
        ]))
        var plan = try ClimateControl.plan(set: ClimateRequest(targetHumidity: 55), on: mist)
        XCTAssertEqual(plan.writes.map(\.characteristic), ["RelativeHumidityDehumidifierThreshold"])
        plan = try ClimateControl.plan(set: ClimateRequest(mode: .humidify, targetTemperature: 21, targetHumidity: 45), on: mist)
        XCTAssertEqual(plan.writes.map(\.characteristic), ["Active", "TargetHumidifierDehumidifierState", "RelativeHumidityHumidifierThreshold"])
        XCTAssertEqual(plan.missing.map(\.field), ["target_temperature"])

        let purifier = try ClimateControl.locate(on: device("Air", service: "AirPurifier", [
            c("Active", 0, .init(format: "uint8")), c("TargetAirPurifierState", 0, .init(format: "uint8"))
        ]))
        plan = try ClimateControl.plan(set: ClimateRequest(mode: .auto), on: purifier)
        XCTAssertEqual(plan.writes.map { $0.value as? Int }, [1, 1])
        XCTAssertNotNil(refusal { try ClimateControl.plan(set: ClimateRequest(mode: .heat), on: purifier) })
    }

    // MARK: Executing

    func testOneFailingFieldIsReportedAndTheOthersAreStillWritten() async throws {
        let thermostat = try thermostat()
        let plan = try ClimateControl.plan(set: ClimateRequest(mode: .auto, heatingThreshold: 17, coolingThreshold: 26, unit: .celsius), on: thermostat.device)
        thermostat.heating.error = Boom()

        let result = await ClimateControl.execute(plan)
        XCTAssertEqual(result.fields.map(\.succeeded), [true, false, true])
        XCTAssertEqual(result.failed, 1)
        XCTAssertNotNil(result.fields[1].dictionary["error"])
        XCTAssertEqual(result.fields[1].dictionary["success"] as? Bool, false)
        XCTAssertEqual(thermostat.mode.value as? Int, 3)
        XCTAssertEqual(thermostat.cooling.value as? Double, 26)
    }

    func testUnreachableDeviceFailsEveryField() async throws {
        let thermostat = try thermostat(reachable: false)
        let result = await ClimateControl.execute(try ClimateControl.plan(set: ClimateRequest(targetTemperature: 21, unit: .celsius), on: thermostat.device))
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.fields[0].dictionary["error"] as? String, "Device not reachable: Hallway")
        XCTAssertTrue(thermostat.target.writes.isEmpty)
    }

    // MARK: Arguments

    func testRequestFromArguments() throws {
        let request = try ClimateRequest(arguments: [
            "mode": "Heat", "target_temperature": 70, "heating_threshold": "66.5", "fan_speed": 40,
            "swing": true, "unit": "F", "cooling_threshold": NSNull()
        ])
        XCTAssertEqual(request, ClimateRequest(mode: .heat, targetTemperature: 70, heatingThreshold: 66.5,
                                               fanSpeed: 40, swing: true, unit: .fahrenheit))
        XCTAssertTrue(try ClimateRequest(arguments: ["unit": "celsius"]).isEmpty)
        XCTAssertThrowsError(try ClimateRequest(arguments: ["mode": "warm"]))
        XCTAssertThrowsError(try ClimateRequest(arguments: ["unit": "kelvin"]))
        XCTAssertThrowsError(try ClimateRequest(arguments: ["target_temperature": true]))
        XCTAssertThrowsError(try ClimateRequest(arguments: ["swing": "yes"]))
    }
}
