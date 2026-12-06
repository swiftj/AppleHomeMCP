import XCTest
@testable import AppleHomeCore

final class HAPCatalogueTests: XCTestCase {
    // MARK: Table integrity

    private func assertWellFormed(_ uuid: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(uuid.count, 36, uuid, file: file, line: line)
        XCTAssertTrue(uuid.hasSuffix(HAPUUID.baseSuffix), uuid, file: file, line: line)
        XCTAssertEqual(uuid, uuid.uppercased(), uuid, file: file, line: line)
        XCTAssertNotNil(UUID(uuidString: uuid), uuid, file: file, line: line)
        XCTAssertEqual(HAPUUID.normalize(uuid), uuid, file: file, line: line)
    }

    private func duplicates(_ values: [String]) -> [String] {
        Dictionary(grouping: values, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
    }

    func testServiceUUIDsAreWellFormedAndUnique() {
        HAPCatalogue.services.forEach { assertWellFormed($0.uuid) }
        XCTAssertEqual(duplicates(HAPCatalogue.services.map(\.uuid)), [])
    }

    func testCharacteristicUUIDsAreWellFormedAndUnique() {
        HAPCatalogue.characteristics.forEach { assertWellFormed($0.uuid) }
        XCTAssertEqual(duplicates(HAPCatalogue.characteristics.map(\.uuid)), [])
    }

    func testNamesAndAliasesAreUniqueWithinTheirKind() {
        let serviceNames = HAPCatalogue.services.flatMap { [$0.name] + $0.aliases }.map { $0.lowercased() }
        XCTAssertEqual(duplicates(serviceNames), [])
        let characteristicNames = HAPCatalogue.characteristics.flatMap { [$0.name] + $0.aliases }.map { $0.lowercased() }
        XCTAssertEqual(duplicates(characteristicNames), [])
    }

    func testNoNameCanBeMistakenForAShortUUID() {
        let names = HAPCatalogue.services.flatMap { [$0.name] + $0.aliases }
            + HAPCatalogue.characteristics.flatMap { [$0.name] + $0.aliases }
        XCTAssertEqual(names.filter(HAPUUID.isAppleDefined), [])
    }

    func testEveryEntryIsFoundByItsUUIDAndItsNames() {
        for entry in HAPCatalogue.services {
            XCTAssertEqual(HAPCatalogue.service(uuid: entry.uuid), entry)
            XCTAssertEqual(HAPCatalogue.service(uuid: entry.shortUUID), entry)
            for name in [entry.name] + entry.aliases {
                XCTAssertEqual(HAPCatalogue.service(named: name), entry)
            }
        }
        for entry in HAPCatalogue.characteristics {
            XCTAssertEqual(HAPCatalogue.characteristic(uuid: entry.uuid), entry)
            XCTAssertEqual(HAPCatalogue.characteristic(uuid: entry.shortUUID), entry)
            for name in [entry.name] + entry.aliases {
                XCTAssertEqual(HAPCatalogue.characteristic(named: name), entry)
            }
        }
    }

    func testEnumLabelsAreUniqueLowerCaseAndOnlyOnIntegers() {
        for entry in HAPCatalogue.characteristics where entry.isEnum {
            XCTAssertEqual(entry.format, .int, entry.name)
            XCTAssertEqual(duplicates(Array(entry.enumLabels.values)), [], entry.name)
            for (raw, label) in entry.enumLabels {
                XCTAssertEqual(label, label.lowercased(), entry.name)
                XCTAssertEqual(entry.rawValue(forLabel: label), raw, entry.name)
            }
        }
    }

    func testOnlyTheThreeNamedCharacteristicsAreSecureByType() {
        let secure = HAPCatalogue.characteristics.filter { $0.writeTier == .secure }.map(\.name).sorted()
        XCTAssertEqual(secure, ["LockTargetState", "SecuritySystemTargetState", "TargetDoorState"])
        XCTAssertTrue(HAPCatalogue.characteristics.allSatisfy { $0.writeTier == .secure || $0.writeTier == .control })
    }

    // MARK: Service lookups

    func testServiceLookupByUUIDInEveryForm() {
        let full = "000000D8-0000-1000-8000-0026BB765291"
        for key in [full, full.lowercased(), "D8", "d8", "0xD8"] {
            XCTAssertEqual(HAPCatalogue.service(uuid: key)?.name, "Television", key)
        }
    }

    func testServiceLookupByNameIgnoresCase() {
        XCTAssertEqual(HAPCatalogue.service(named: "Lightbulb")?.uuid, "00000043-0000-1000-8000-0026BB765291")
        XCTAssertEqual(HAPCatalogue.service(named: "lightbulb")?.shortUUID, "43")
        XCTAssertEqual(HAPCatalogue.service(named: "INPUTSOURCE")?.shortUUID, "D9")
        XCTAssertEqual(HAPCatalogue.service(named: "FanV2")?.shortUUID, "B7")
    }

    func testRequiredServicesArePresent() {
        let required = [
            "Lightbulb", "Switch", "Outlet", "Fan", "Fanv2", "GarageDoorOpener", "LockMechanism", "Thermostat",
            "HeaterCooler", "HumidifierDehumidifier", "AirPurifier", "WindowCovering", "Window", "Door",
            "SecuritySystem", "Valve", "IrrigationSystem", "Faucet", "Speaker", "Television", "InputSource",
            "TelevisionSpeaker", "TemperatureSensor", "HumiditySensor", "LightSensor", "AirQualitySensor",
            "SmokeSensor", "CarbonMonoxideSensor", "CarbonDioxideSensor", "LeakSensor", "MotionSensor",
            "OccupancySensor", "ContactSensor", "StatelessProgrammableSwitch", "Doorbell", "Battery",
            "AccessoryInformation"
        ]
        XCTAssertEqual(required.filter { HAPCatalogue.service(named: $0) == nil }, [])
    }

    /// The short UUIDs listed for the Television family in ROADMAP.md, item 2.
    func testTelevisionFamilyMatchesTheRoadmapTable() {
        XCTAssertEqual(HAPCatalogue.service(named: "Television")?.shortUUID, "D8")
        XCTAssertEqual(HAPCatalogue.service(named: "InputSource")?.shortUUID, "D9")
        XCTAssertEqual(HAPCatalogue.service(named: "TelevisionSpeaker")?.shortUUID, "113")
        let expected = [
            "Active": "B0", "ActiveIdentifier": "E7", "ConfiguredName": "E3", "RemoteKey": "E1",
            "CurrentMediaState": "E0", "VolumeSelector": "EA", "Mute": "11A"
        ]
        for (name, short) in expected {
            XCTAssertEqual(HAPCatalogue.characteristic(named: name)?.shortUUID, short, name)
        }
    }

    func testSpeakerAndTelevisionSpeakerAreOneEntry() {
        let speaker = HAPCatalogue.service(named: "Speaker")
        XCTAssertNotNil(speaker)
        XCTAssertEqual(HAPCatalogue.service(named: "TelevisionSpeaker"), speaker)
        XCTAssertEqual(HAPCatalogue.serviceName(for: "113"), "Speaker")
    }

    func testLegacyDeviceTypeStringsAreKept() {
        let expected = [
            "Lightbulb": "light", "Switch": "switch", "Outlet": "outlet", "Fan": "fan", "Fanv2": "fan",
            "GarageDoorOpener": "garage_door", "LockMechanism": "lock", "Thermostat": "thermostat",
            "TemperatureSensor": "sensor"
        ]
        for (name, type) in expected {
            XCTAssertEqual(HAPCatalogue.service(named: name)?.deviceType, type, name)
        }
        XCTAssertEqual(HAPCatalogue.deviceType(forServiceUUID: "43"), "light")
        XCTAssertEqual(HAPCatalogue.deviceType(forServiceUUID: "00000041-0000-1000-8000-0026bb765291"), "garage_door")
        XCTAssertEqual(HAPCatalogue.deviceType(forServiceUUID: "FFFF"), "unknown")
    }

    func testHousekeepingServicesAreNotUserFacing() {
        XCTAssertEqual(HAPCatalogue.service(named: "AccessoryInformation")?.isUserFacing, false)
        XCTAssertEqual(HAPCatalogue.service(named: "ProtocolInformation")?.isUserFacing, false)
        XCTAssertEqual(HAPCatalogue.service(named: "Lightbulb")?.isUserFacing, true)
        XCTAssertEqual(HAPCatalogue.service(named: "Television")?.isUserFacing, true)
        XCTAssertEqual(HAPCatalogue.service(named: "MotionSensor")?.isUserFacing, true)
    }

    // MARK: Characteristic lookups

    func testCharacteristicLookupByUUIDInEveryForm() {
        let full = "00000008-0000-1000-8000-0026BB765291"
        for key in [full, full.lowercased(), "8", "0x8", "08"] {
            XCTAssertEqual(HAPCatalogue.characteristic(uuid: key)?.name, "Brightness", key)
        }
        XCTAssertEqual(HAPCatalogue.characteristic(uuid: "11a")?.name, "Mute")
    }

    func testCharacteristicLookupByNameIgnoresCase() {
        XCTAssertEqual(HAPCatalogue.characteristic(named: "TargetDoorState")?.shortUUID, "32")
        XCTAssertEqual(HAPCatalogue.characteristic(named: "targetdoorstate")?.shortUUID, "32")
        XCTAssertEqual(HAPCatalogue.characteristic(named: "ActiveIdentifier")?.shortUUID, "E7")
    }

    func testPowerStateKeepsItsNameAndAnswersToOn() {
        let power = HAPCatalogue.characteristic(uuid: "25")
        XCTAssertEqual(power?.name, "PowerState")
        XCTAssertEqual(HAPCatalogue.characteristic(named: "On"), power)
        XCTAssertEqual(HAPCatalogue.characteristic(named: "PowerState"), power)
    }

    func testFormatsAndUnits() {
        func entry(_ name: String) -> HAPCharacteristicEntry? { HAPCatalogue.characteristic(named: name) }
        XCTAssertEqual(entry("PowerState")?.format, .bool)
        XCTAssertEqual(entry("Brightness")?.format, .int)
        XCTAssertEqual(entry("Brightness")?.unit, .percentage)
        XCTAssertEqual(entry("CurrentTemperature")?.format, .float)
        XCTAssertEqual(entry("CurrentTemperature")?.unit, .celsius)
        XCTAssertEqual(entry("Hue")?.unit, .arcdegrees)
        XCTAssertEqual(entry("CurrentAmbientLightLevel")?.unit, .lux)
        XCTAssertEqual(entry("SetDuration")?.unit, .seconds)
        XCTAssertEqual(entry("ConfiguredName")?.format, .string)
        XCTAssertEqual(entry("DisplayOrder")?.format, .tlv)
        XCTAssertEqual(entry("ProductData")?.format, .data)
        XCTAssertNil(entry("PowerState")?.unit)
    }

    func testWritableFlagFollowsHAP() {
        XCTAssertEqual(HAPCatalogue.characteristic(named: "Brightness")?.isWritable, true)
        XCTAssertEqual(HAPCatalogue.characteristic(named: "RemoteKey")?.isWritable, true)
        XCTAssertEqual(HAPCatalogue.characteristic(named: "CurrentDoorState")?.isWritable, false)
        XCTAssertEqual(HAPCatalogue.characteristic(named: "BatteryLevel")?.isWritable, false)
    }

    func testBatteryAndStatusCharacteristicsArePresent() {
        let names = ["StatusLowBattery", "BatteryLevel", "ChargingState", "StatusActive", "StatusFault", "StatusTampered", "Name"]
        XCTAssertEqual(names.filter { HAPCatalogue.characteristic(named: $0) == nil }, [])
    }

    func testUnknownTypesReturnNilAndDisplayNameFallsBackToTheUUID() {
        let vendor = "e863f10a-079e-48ff-8f27-9c2605a29f52"
        XCTAssertNil(HAPCatalogue.service(uuid: vendor))
        XCTAssertNil(HAPCatalogue.characteristic(uuid: vendor))
        XCTAssertNil(HAPCatalogue.service(uuid: "FFFF"))
        XCTAssertNil(HAPCatalogue.characteristic(uuid: "FFFF"))
        XCTAssertNil(HAPCatalogue.service(named: "NoSuchService"))
        XCTAssertNil(HAPCatalogue.characteristic(named: "NoSuchCharacteristic"))

        XCTAssertEqual(HAPCatalogue.serviceName(for: vendor), vendor)
        XCTAssertEqual(HAPCatalogue.characteristicName(for: vendor), vendor)
        XCTAssertEqual(HAPCatalogue.characteristicName(for: "FFFF"), "0000FFFF-0000-1000-8000-0026BB765291")
        XCTAssertEqual(HAPCatalogue.serviceName(for: "d8"), "Television")
        XCTAssertEqual(HAPCatalogue.characteristicName(for: "00000008-0000-1000-8000-0026bb765291"), "Brightness")
    }

    // MARK: Enumerations

    func testDoorStateDecodesAndEncodes() throws {
        let entry = try XCTUnwrap(HAPCatalogue.characteristic(named: "CurrentDoorState"))
        XCTAssertEqual((0...4).map { entry.label(for: $0) }, ["open", "closed", "opening", "closing", "stopped"])
        for raw in 0...4 {
            let label = try XCTUnwrap(entry.label(for: raw))
            XCTAssertEqual(entry.rawValue(forLabel: label), raw)
        }
        XCTAssertEqual(HAPCatalogue.enumLabel(characteristicUUID: "E", rawValue: 3), "closing")
        XCTAssertEqual(HAPCatalogue.rawValue(characteristicUUID: "E", label: "Closing"), 3)
        XCTAssertEqual(HAPCatalogue.rawValue(characteristicUUID: "32", label: "open"), 0)
        XCTAssertEqual(HAPCatalogue.rawValue(characteristicUUID: "32", label: "closed"), 1)
    }

    func testLockStateDecodesAndEncodes() throws {
        let current = try XCTUnwrap(HAPCatalogue.characteristic(named: "LockCurrentState"))
        XCTAssertEqual(current.shortUUID, "1D")
        XCTAssertEqual((0...3).map { current.label(for: $0) }, ["unsecured", "secured", "jammed", "unknown"])
        for raw in 0...3 {
            let label = try XCTUnwrap(current.label(for: raw))
            XCTAssertEqual(current.rawValue(forLabel: label), raw)
        }
        let target = try XCTUnwrap(HAPCatalogue.characteristic(named: "LockTargetState"))
        XCTAssertEqual(target.shortUUID, "1E")
        XCTAssertEqual(target.rawValue(forLabel: "secured"), 1)
        XCTAssertEqual(target.label(for: 0), "unsecured")
    }

    func testRemoteKeyDecodesAndEncodes() throws {
        let entry = try XCTUnwrap(HAPCatalogue.characteristic(named: "RemoteKey"))
        let expected = [
            0: "rewind", 1: "fast_forward", 2: "next_track", 3: "previous_track", 4: "arrow_up", 5: "arrow_down",
            6: "arrow_left", 7: "arrow_right", 8: "select", 9: "back", 10: "exit", 11: "play_pause", 15: "information"
        ]
        XCTAssertEqual(entry.enumLabels, expected)
        for (raw, label) in expected {
            XCTAssertEqual(entry.label(for: raw), label)
            XCTAssertEqual(entry.rawValue(forLabel: label), raw)
        }
        XCTAssertEqual(entry.rawValue(forLabel: "Arrow Up"), 4)
        XCTAssertEqual(entry.rawValue(forLabel: "play-pause"), 11)
    }

    func testOtherEnumerations() {
        XCTAssertEqual(HAPCatalogue.characteristic(named: "TargetHeatingCoolingState")?.enumLabels,
                       [0: "off", 1: "heat", 2: "cool", 3: "auto"])
        XCTAssertEqual(HAPCatalogue.characteristic(named: "SecuritySystemTargetState")?.enumLabels,
                       [0: "stay_arm", 1: "away_arm", 2: "night_arm", 3: "disarm"])
        XCTAssertEqual(HAPCatalogue.characteristic(named: "CurrentMediaState")?.enumLabels,
                       [0: "play", 1: "pause", 2: "stop", 4: "loading", 5: "interrupted"])
        XCTAssertEqual(HAPCatalogue.characteristic(named: "Active")?.enumLabels, [0: "inactive", 1: "active"])
        XCTAssertEqual(HAPCatalogue.characteristic(named: "VolumeSelector")?.enumLabels, [0: "increment", 1: "decrement"])
    }

    func testUnknownRawValueAndLabelDecodeToNil() {
        XCTAssertNil(HAPCatalogue.enumLabel(characteristicUUID: "E", rawValue: 5))
        XCTAssertNil(HAPCatalogue.enumLabel(characteristicUUID: "E", rawValue: -1))
        XCTAssertNil(HAPCatalogue.enumLabel(characteristicUUID: "E1", rawValue: 12))
        XCTAssertNil(HAPCatalogue.rawValue(characteristicUUID: "E", label: "ajar"))
        // Not an enumeration, and not in the catalogue at all.
        XCTAssertNil(HAPCatalogue.enumLabel(characteristicUUID: "8", rawValue: 1))
        XCTAssertNil(HAPCatalogue.enumLabel(characteristicUUID: "FFFF", rawValue: 0))
    }

    // MARK: Write risk

    private func uuid(service name: String) -> String {
        HAPCatalogue.service(named: name)!.uuid
    }

    private func uuid(characteristic name: String) -> String {
        HAPCatalogue.characteristic(named: name)!.uuid
    }

    func testSecureCharacteristicsAreSecureByType() {
        XCTAssertEqual(HAPCatalogue.characteristic(named: "LockTargetState")?.writeTier, .secure)
        XCTAssertEqual(HAPCatalogue.characteristic(named: "TargetDoorState")?.writeTier, .secure)
        XCTAssertEqual(HAPCatalogue.characteristic(named: "SecuritySystemTargetState")?.writeTier, .secure)
    }

    func testSecureCharacteristicsStaySecureOnAnyService() {
        let vendorService = "e863f007-079e-48ff-8f27-9c2605a29f52"
        for name in ["LockTargetState", "TargetDoorState", "SecuritySystemTargetState"] {
            let characteristic = uuid(characteristic: name)
            XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: nil, characteristicUUID: characteristic), .secure, name)
            XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: vendorService, characteristicUUID: characteristic), .secure, name)
            XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: uuid(service: "Switch"), characteristicUUID: characteristic), .secure, name)
        }
    }

    func testTargetPositionIsSecureOnADoorAndControlOnAWindowCovering() {
        let targetPosition = uuid(characteristic: "TargetPosition")
        XCTAssertEqual(HAPCatalogue.characteristic(uuid: targetPosition)?.writeTier, .control)
        XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: uuid(service: "Door"), characteristicUUID: targetPosition), .secure)
        XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: uuid(service: "WindowCovering"), characteristicUUID: targetPosition), .control)
        XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: uuid(service: "Window"), characteristicUUID: targetPosition), .control)
        // Short and lower-case forms resolve the same way.
        XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: "81", characteristicUUID: "7c"), .secure)
        XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: "8C", characteristicUUID: "7C"), .control)
    }

    func testEverythingOnASecureServiceIsSecure() {
        let vendorCharacteristic = "e863f10a-079e-48ff-8f27-9c2605a29f52"
        for service in ["LockMechanism", "LockManagement", "GarageDoorOpener", "Door", "SecuritySystem"] {
            let serviceUUID = uuid(service: service)
            XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: serviceUUID, characteristicUUID: uuid(characteristic: "Name")), .secure, service)
            XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: serviceUUID, characteristicUUID: vendorCharacteristic), .secure, service)
        }
    }

    func testBrightnessIsControl() {
        let brightness = uuid(characteristic: "Brightness")
        XCTAssertEqual(HAPCatalogue.characteristic(uuid: brightness)?.writeTier, .control)
        XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: uuid(service: "Lightbulb"), characteristicUUID: brightness), .control)
        XCTAssertEqual(HAPCatalogue.writeTier(serviceUUID: nil, characteristicUUID: brightness), .control)
    }

    func testOrdinaryWritesAreControl() {
        let cases = [
            ("Television", "Active"), ("Television", "RemoteKey"), ("Thermostat", "TargetTemperature"),
            ("Switch", "PowerState"), ("Valve", "SetDuration"), ("Speaker", "Mute")
        ]
        for (service, characteristic) in cases {
            XCTAssertEqual(
                HAPCatalogue.writeTier(serviceUUID: uuid(service: service), characteristicUUID: uuid(characteristic: characteristic)),
                .control,
                "\(service).\(characteristic)"
            )
        }
        // An unknown characteristic on an unknown service is control, not secure.
        XCTAssertEqual(
            HAPCatalogue.writeTier(
                serviceUUID: "e863f007-079e-48ff-8f27-9c2605a29f52",
                characteristicUUID: "e863f10a-079e-48ff-8f27-9c2605a29f52"
            ),
            .control
        )
    }
}
