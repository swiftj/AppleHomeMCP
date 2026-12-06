import XCTest
@testable import AppleHomeCore

@MainActor
final class CharacteristicAccessTests: XCTestCase {
    private enum T {
        static let lock = "00000045-0000-1000-8000-0026BB765291"
        static let garage = "00000041-0000-1000-8000-0026BB765291"
        static let door = "00000081-0000-1000-8000-0026BB765291"
        static let covering = "0000008C-0000-1000-8000-0026BB765291"
        static let security = "0000007E-0000-1000-8000-0026BB765291"
        static let lockTarget = "0000001E-0000-1000-8000-0026BB765291"
        static let doorTarget = "00000032-0000-1000-8000-0026BB765291"
        static let securityTarget = "00000067-0000-1000-8000-0026BB765291"
        static let targetPosition = "0000007C-0000-1000-8000-0026BB765291"
        static let currentTemperature = "00000011-0000-1000-8000-0026BB765291"
        static let vendor = "E863F10D-079E-48FF-8F27-9C2605A29F52"
    }

    private struct Boom: Error {}

    override func setUp() {
        super.setUp()
        CharacteristicAccess.readBackDelay = 0
    }

    private func brightness(_ value: Int = 100) -> FakeCharacteristic {
        FakeCharacteristic(FakeType.brightness, value: value,
                           metadata: .init(format: "int", units: "percentage", minimum: 0, maximum: 100, step: 1))
    }

    private func device(_ accessory: FakeAccessory, service: FakeService? = nil) -> ResolvedDevice {
        let room = FakeRoom("Office")
        accessory.room = room
        let home = FakeHome("Home", rooms: [room], accessories: [accessory])
        return ResolvedDevice(home: home, accessory: accessory, service: service)
    }

    private func lamp() -> (ResolvedDevice, FakeCharacteristic, FakeCharacteristic) {
        let power = FakeCharacteristic.power(true)
        let level = brightness(80)
        let light = FakeService("Light", type: FakeType.lightbulb, isPrimary: true, characteristics: [power, level])
        return (device(FakeAccessory("Lamp", services: [.info(), light])), power, level)
    }

    private func refusal(_ body: () async throws -> [String: Any]) async -> CharacteristicError? {
        do { _ = try await body(); return nil } catch { return error as? CharacteristicError }
    }

    // MARK: Describe

    func testDescribeListsEveryServiceAndCharacteristicWithNamesAndMetadata() throws {
        let (lamp, _, _) = lamp()
        let described = CharacteristicAccess.describe(lamp)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(described))
        XCTAssertEqual(described["name"] as? String, "Lamp")
        XCTAssertEqual(described["room"] as? String, "Office")
        XCTAssertEqual(described["manufacturer"] as? String, "Acme")
        XCTAssertEqual(described["firmware"] as? String, "1.0")

        let services = try XCTUnwrap(described["services"] as? [[String: Any]])
        XCTAssertEqual(services.map { $0["type"] as? String }, ["AccessoryInformation", "Lightbulb"])
        XCTAssertEqual(services[1]["deviceType"] as? String, "light")
        XCTAssertEqual(services[1]["uuid"] as? String, "43")

        let characteristics = try XCTUnwrap(services[1]["characteristics"] as? [[String: Any]])
        let level = try XCTUnwrap(characteristics.first { $0["name"] as? String == "Brightness" })
        XCTAssertEqual(level["value"] as? Int, 80)
        XCTAssertEqual(level["minimum"] as? Double, 0)
        XCTAssertEqual(level["maximum"] as? Double, 100)
        XCTAssertEqual(level["unit"] as? String, "percentage")
        XCTAssertEqual(level["writable"] as? Bool, true)
        XCTAssertEqual(level["writeTier"] as? String, "control")
        XCTAssertEqual(characteristics[0]["value"] as? Bool, true)
    }

    func testDescribeDecodesEnumsAndMarksSecureWrites() throws {
        let target = FakeCharacteristic(T.doorTarget, value: 1, metadata: .init(format: "uint8"))
        let garage = device(FakeAccessory("Garage", services: [FakeService("Door", type: T.garage, characteristics: [target])]))
        let services = try XCTUnwrap(CharacteristicAccess.describe(garage)["services"] as? [[String: Any]])
        let described = try XCTUnwrap((services[0]["characteristics"] as? [[String: Any]])?.first)
        XCTAssertEqual(described["name"] as? String, "TargetDoorState")
        XCTAssertEqual(described["label"] as? String, "closed")
        XCTAssertEqual(described["writeTier"] as? String, "secure")
        XCTAssertEqual((described["validValues"] as? [[String: Any]])?.count, 2)
    }

    func testDescribeKeepsVendorCharacteristicsByUUID() throws {
        let vendor = FakeCharacteristic(T.vendor, value: 12.5, metadata: .init(format: "float"))
        let plug = device(FakeAccessory("Plug", services: [FakeService("Outlet", type: FakeType.switchService, characteristics: [vendor])]))
        let services = try XCTUnwrap(CharacteristicAccess.describe(plug)["services"] as? [[String: Any]])
        let described = try XCTUnwrap((services[0]["characteristics"] as? [[String: Any]])?.first)
        XCTAssertEqual(described["name"] as? String, T.vendor)
        XCTAssertEqual(described["uuid"] as? String, T.vendor)
        XCTAssertEqual(described["value"] as? Double, 12.5)
    }

    func testDescribeFreshReadsFromTheDeviceAndMarksFailedReadsCached() async throws {
        let (lamp, power, level) = lamp()
        power.freshValue = false
        level.error = Boom()
        let described = await CharacteristicAccess.describeFresh(lamp)
        XCTAssertEqual(described["values"] as? String, "fresh")
        let services = try XCTUnwrap(described["services"] as? [[String: Any]])
        let characteristics = try XCTUnwrap(services[1]["characteristics"] as? [[String: Any]])
        XCTAssertEqual(characteristics[0]["value"] as? Bool, false)
        XCTAssertNil(characteristics[0]["cached"])
        XCTAssertEqual(characteristics[1]["value"] as? Int, 80)
        XCTAssertEqual(characteristics[1]["cached"] as? Bool, true)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(described))
    }

    func testDescribeFreshOnUnreachableAccessoryUsesTheCache() async {
        let (lamp, power, _) = lamp()
        (lamp.accessory as? FakeAccessory)?.isReachable = false
        power.freshValue = false
        let described = await CharacteristicAccess.describeFresh(lamp)
        XCTAssertEqual(described["values"] as? String, "cached")
    }

    // MARK: Locate

    func testLocateByNameAliasShortAndFullUUID() throws {
        let (lamp, _, level) = lamp()
        for query in ["Brightness", "brightness", "8", FakeType.brightness, FakeType.brightness.lowercased()] {
            XCTAssertTrue(try CharacteristicAccess.locate(query, on: lamp).characteristic as AnyObject === level, query)
        }
        XCTAssertEqual(try CharacteristicAccess.locate("On", on: lamp).name, "PowerState")
    }

    func testLocateVendorCharacteristicByUUID() throws {
        let vendor = FakeCharacteristic(T.vendor, value: 1)
        let plug = device(FakeAccessory("Plug", services: [FakeService("Outlet", type: FakeType.switchService, characteristics: [vendor])]))
        XCTAssertTrue(try CharacteristicAccess.locate(T.vendor.lowercased(), on: plug).characteristic as AnyObject === vendor)
    }

    func testLocateUnknownListsWhatIsAvailable() {
        let (lamp, _, _) = lamp()
        XCTAssertThrowsError(try CharacteristicAccess.locate("Hue", on: lamp)) { error in
            guard case CharacteristicError.notFound(_, let available)? = error as? CharacteristicError else { return XCTFail() }
            XCTAssertEqual(available, ["Brightness", "PowerState"])
        }
    }

    func testSameCharacteristicOnTwoServicesIsAmbiguousUntilAServiceIsNamed() throws {
        let fan = FakeService.fan("Ceiling Fan")
        let light = FakeService.lightbulb("Fan Light")
        let combo = device(FakeAccessory("Fan", services: [fan, light]))
        XCTAssertThrowsError(try CharacteristicAccess.locate("PowerState", on: combo)) { error in
            guard case CharacteristicError.ambiguous(_, let services)? = error as? CharacteristicError else { return XCTFail() }
            XCTAssertEqual(services.map(\.name), ["Ceiling Fan", "Fan Light"])
        }
        XCTAssertTrue(try CharacteristicAccess.locate("PowerState", on: combo, service: "fan light").service as AnyObject === light)
        XCTAssertTrue(try CharacteristicAccess.locate("PowerState", on: combo, service: fan.id).service as AnyObject === fan)
        XCTAssertTrue(try CharacteristicAccess.locate("PowerState", on: combo, service: "Lightbulb").service as AnyObject === light)

        let viaServiceID = device(FakeAccessory("Fan", services: [fan, light]), service: light)
        XCTAssertTrue(try CharacteristicAccess.locate("PowerState", on: viaServiceID).service as AnyObject === light)
    }

    // MARK: Read

    func testReadReturnsFreshValuesInRequestOrder() async {
        let (lamp, power, level) = lamp()
        power.freshValue = false
        level.freshValue = 30
        let results = await CharacteristicAccess.read(["Brightness", "PowerState"], on: lamp)
        XCTAssertEqual(results.map { $0["characteristic"] as? String }, ["Brightness", "PowerState"])
        XCTAssertEqual(results[0]["value"] as? Int, 30)
        XCTAssertEqual(results[0]["cached"] as? Bool, false)
        XCTAssertEqual(results[1]["value"] as? Bool, false)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(results))
    }

    func testOneBadNameDoesNotFailTheOthers() async {
        let (lamp, _, _) = lamp()
        let results = await CharacteristicAccess.read(["Nope", "Brightness"], on: lamp)
        XCTAssertEqual(results[0]["error"] as? String, "Characteristic not found: Nope")
        XCTAssertEqual(results[1]["value"] as? Int, 80)
    }

    func testUnreachableAccessoryReturnsCachedValueLabelledCached() async {
        let (lamp, _, level) = lamp()
        (lamp.accessory as? FakeAccessory)?.isReachable = false
        level.freshValue = 5
        let result = await CharacteristicAccess.read(["Brightness"], on: lamp)[0]
        XCTAssertEqual(result["value"] as? Int, 80)
        XCTAssertEqual(result["cached"] as? Bool, true)
        XCTAssertEqual(result["readError"] as? String, "Device not reachable")
    }

    func testFailedReadFallsBackToCachedValue() async {
        let (lamp, _, level) = lamp()
        level.error = Boom()
        let result = await CharacteristicAccess.read(["Brightness"], on: lamp)[0]
        XCTAssertEqual(result["value"] as? Int, 80)
        XCTAssertEqual(result["cached"] as? Bool, true)
        XCTAssertNotNil(result["readError"])
    }

    func testReadDecodesEnumLabel() async {
        let state = FakeCharacteristic(T.currentTemperature, value: 21.5, metadata: .init(format: "float", units: "celsius"))
        let sensor = device(FakeAccessory("Sensor", services: [FakeService("Temp", type: FakeType.switchService, characteristics: [state])]))
        let result = await CharacteristicAccess.read(["CurrentTemperature"], on: sensor)[0]
        XCTAssertEqual(result["value"] as? Double, 21.5)
        XCTAssertEqual(result["unit"] as? String, "celsius")
    }

    // MARK: Write

    func testWriteReturnsPreviousRequestedAndReadBack() async throws {
        let (lamp, _, level) = lamp()
        let result = try await CharacteristicAccess.write("Brightness", value: "40", on: lamp)
        XCTAssertEqual(level.writes.count, 1)
        XCTAssertEqual(level.writes[0] as? Int, 40)
        XCTAssertEqual(result["previous"] as? Int, 80)
        XCTAssertEqual(result["requested"] as? Int, 40)
        XCTAssertEqual(result["readBack"] as? Int, 40)
        XCTAssertEqual(result["confirmed"] as? Bool, true)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
    }

    func testWriteCoercesBooleans() async throws {
        let (lamp, power, _) = lamp()
        _ = try await CharacteristicAccess.write("PowerState", value: "off", on: lamp)
        XCTAssertEqual(power.writes[0] as? Bool, false)
    }

    func testReadBackMismatchIsReportedNotHidden() async throws {
        let (lamp, _, level) = lamp()
        level.freshValue = 80 // the device accepts the write but stays where it was
        let result = try await CharacteristicAccess.write("Brightness", value: 40, on: lamp)
        XCTAssertEqual(result["requested"] as? Int, 40)
        XCTAssertEqual(result["readBack"] as? Int, 80)
        XCTAssertEqual(result["confirmed"] as? Bool, false)
    }

    func testOutOfRangeWriteIsRefusedBeforeTouchingTheDevice() async {
        let (lamp, _, level) = lamp()
        let error = await refusal { try await CharacteristicAccess.write("Brightness", value: 150, on: lamp) }
        guard case .invalidValue(_, _, let fields)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(fields["nearest"] as? Int, 100)
        XCTAssertTrue(level.writes.isEmpty)
    }

    func testReadOnlyCharacteristicIsRefused() async {
        let temperature = FakeCharacteristic(T.currentTemperature, value: 20, properties: .init(readable: true),
                                             metadata: .init(format: "float"))
        let sensor = device(FakeAccessory("Sensor", services: [FakeService("Temp", type: FakeType.switchService, characteristics: [temperature])]))
        let error = await refusal { try await CharacteristicAccess.write("CurrentTemperature", value: 25, on: sensor) }
        guard case .notWritable? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(temperature.writes.isEmpty)
    }

    func testUnreachableAccessoryIsRefused() async {
        let (lamp, _, level) = lamp()
        (lamp.accessory as? FakeAccessory)?.isReachable = false
        let error = await refusal { try await CharacteristicAccess.write("Brightness", value: 10, on: lamp) }
        guard case .unreachable? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertTrue(level.writes.isEmpty)
    }

    func testWriteFailureFromTheDeviceIsThrown() async {
        let (lamp, _, level) = lamp()
        level.error = Boom()
        do {
            _ = try await CharacteristicAccess.write("Brightness", value: 10, on: lamp)
            XCTFail("expected a throw")
        } catch {
            XCTAssertTrue(error is Boom)
        }
    }

    func testWriteOnlyCharacteristicHasNoReadBack() async throws {
        let key = FakeCharacteristic("000000E1-0000-1000-8000-0026BB765291", properties: .init(writable: true),
                                     metadata: .init(format: "uint8"))
        let tv = device(FakeAccessory("TV", services: [FakeService("TV", type: "000000D8-0000-1000-8000-0026BB765291", characteristics: [key])]))
        let result = try await CharacteristicAccess.write("RemoteKey", value: "select", on: tv)
        XCTAssertEqual(key.writes[0] as? Int, 8)
        XCTAssertTrue(result["readBack"] is NSNull)
        XCTAssertEqual(result["confirmed"] as? Bool, false)
    }

    // MARK: Secure writes are refused

    private func assertSecure(_ characteristicType: String, serviceType: String, value: Any,
                              file: StaticString = #filePath, line: UInt = #line) async {
        let target = FakeCharacteristic(characteristicType, value: 1, metadata: .init(format: "uint8"))
        let accessory = FakeAccessory("Secure", services: [FakeService("S", type: serviceType, characteristics: [target])])
        let name = HAPCatalogue.characteristicName(for: characteristicType)
        // By name and by raw UUID: the generic tool must not be a way round the gate.
        for query in [name, characteristicType] {
            let error = await refusal { try await CharacteristicAccess.write(query, value: value, on: self.device(accessory)) }
            guard case .secure? = error else { return XCTFail("\(query): \(String(describing: error))", file: file, line: line) }
            XCTAssertEqual(error?.fields["riskTier"] as? String, "secure", file: file, line: line)
        }
        XCTAssertTrue(target.writes.isEmpty, file: file, line: line)
    }

    func testLockTargetStateIsRefused() async {
        await assertSecure(T.lockTarget, serviceType: T.lock, value: 0)
    }

    func testGarageDoorTargetStateIsRefused() async {
        await assertSecure(T.doorTarget, serviceType: T.garage, value: "open")
    }

    func testSecuritySystemTargetStateIsRefused() async {
        await assertSecure(T.securityTarget, serviceType: T.security, value: 3)
    }

    func testDoorPositionIsRefusedButBlindPositionIsAllowed() async throws {
        await assertSecure(T.targetPosition, serviceType: T.door, value: 100)

        let position = FakeCharacteristic(T.targetPosition, value: 0, metadata: .init(format: "uint8", minimum: 0, maximum: 100, step: 1))
        let blind = device(FakeAccessory("Blind", services: [FakeService("Blind", type: T.covering, characteristics: [position])]))
        let result = try await CharacteristicAccess.write("TargetPosition", value: 50, on: blind)
        XCTAssertEqual(position.writes[0] as? Int, 50)
        XCTAssertEqual(result["confirmed"] as? Bool, true)
    }

    func testAnyWritableCharacteristicOnALockServiceIsRefused() async {
        await assertSecure(FakeType.powerState, serviceType: T.lock, value: true)
    }
}
