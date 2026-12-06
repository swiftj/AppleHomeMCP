import XCTest
@testable import AppleHomeCore

final class ServiceResolutionTests: XCTestCase {
    let controllable: Set<String> = [FakeType.lightbulb, FakeType.fan, FakeType.switchService]

    /// Builds a one-accessory home and resolves the accessory by name.
    private func device(_ services: [FakeService]) throws -> (DeviceResolver, ResolvedDevice) {
        let accessory = FakeAccessory("Ceiling Fan", room: FakeRoom("Lounge"), services: services)
        let resolver = DeviceResolver(homes: [FakeHome(accessories: [accessory])])
        return (resolver, try resolver.resolve(DeviceSelector(target: .name("Ceiling Fan", room: nil, home: nil))))
    }

    private func assertThrows(_ services: [FakeService], service: String? = nil, _ expected: AddressingError,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let (resolver, device) = try device(services)
        XCTAssertThrowsError(try resolver.service(of: device, matching: service, acceptableTypes: controllable),
                             file: file, line: line) { error in
            XCTAssertEqual(error as? AddressingError, expected, file: file, line: line)
        }
    }

    private func candidates(_ services: [FakeService]) -> [ServiceCandidate] {
        services.map { ServiceCandidate(id: $0.id, name: $0.name, typeUUID: $0.typeUUID) }
    }

    func testSingleServiceAccessoryNeedsNoSelector() throws {
        let light = FakeService.lightbulb()
        let (resolver, device) = try device([.info(), light])
        XCTAssertEqual(try resolver.service(of: device, acceptableTypes: controllable).id, light.id)
    }

    func testAcceptableTypesAreComparedIgnoringCase() throws {
        let light = FakeService.lightbulb()
        let (resolver, device) = try device([light])
        let types: Set<String> = [FakeType.lightbulb.lowercased()]
        XCTAssertEqual(try resolver.service(of: device, acceptableTypes: types).id, light.id)
    }

    func testFanWithLightIsAmbiguousAndListsServices() throws {
        let services: [FakeService] = [.info(), .fan(), .lightbulb()]
        let expected = AddressingError.ambiguousService(accessory: "Ceiling Fan",
                                                        candidates: candidates(Array(services.dropFirst())))
        try assertThrows(services, expected)

        let listed = expected.fields["candidates"] as? [[String: Any]]
        XCTAssertEqual(listed?.compactMap { $0["id"] as? String }, [services[1].id, services[2].id])
        XCTAssertEqual(listed?.compactMap { $0["name"] as? String }, ["Fan", "Light"])
        XCTAssertEqual(listed?.compactMap { $0["typeUUID"] as? String }, [FakeType.fan, FakeType.lightbulb])
    }

    func testPrimaryServiceBreaksTheTie() throws {
        let fan = FakeService.fan(isPrimary: true)
        let (resolver, device) = try device([fan, .lightbulb()])
        XCTAssertEqual(try resolver.service(of: device, acceptableTypes: controllable).id, fan.id)
    }

    func testPrimaryServiceOfAnUnacceptableTypeDoesNotCount() throws {
        let info = FakeService("Accessory Information", type: FakeType.accessoryInformation, isPrimary: true)
        let services: [FakeService] = [info, .fan(), .lightbulb()]
        try assertThrows(services, .ambiguousService(accessory: "Ceiling Fan",
                                                     candidates: candidates(Array(services.dropFirst()))))
    }

    func testTwoPrimaryServicesAreStillAmbiguous() throws {
        let services: [FakeService] = [.fan(isPrimary: true), .lightbulb(isPrimary: true)]
        try assertThrows(services, .ambiguousService(accessory: "Ceiling Fan", candidates: candidates(services)))
    }

    func testServiceSelectedByID() throws {
        let light = FakeService.lightbulb()
        let (resolver, device) = try device([.fan(isPrimary: true), light])
        let service = try resolver.service(of: device, matching: light.id.lowercased(), acceptableTypes: controllable)
        XCTAssertEqual(service.id, light.id)
    }

    func testServiceSelectedByNameIgnoringCaseAndSpaces() throws {
        let light = FakeService.lightbulb("Fan Light")
        let (resolver, device) = try device([.fan(), light])
        let service = try resolver.service(of: device, matching: " fan light ", acceptableTypes: controllable)
        XCTAssertEqual(service.id, light.id)
    }

    func testDeviceAddressedByServiceIDUsesThatService() throws {
        let light = FakeService.lightbulb()
        let fan = FakeService.fan(isPrimary: true)
        let accessory = FakeAccessory("Ceiling Fan", services: [fan, light])
        let resolver = DeviceResolver(homes: [FakeHome(accessories: [accessory])])
        let device = try resolver.resolve(DeviceSelector(target: .id(light.id)))

        XCTAssertEqual(try resolver.service(of: device, acceptableTypes: controllable).id, light.id)
        // An explicit `service` argument still wins.
        XCTAssertEqual(try resolver.service(of: device, matching: "Fan", acceptableTypes: controllable).id, fan.id)
    }

    func testUnknownServiceListsWhatIsAvailable() throws {
        let services: [FakeService] = [.fan(), .lightbulb()]
        let expected = AddressingError.serviceNotFound(query: "Heater", available: candidates(services))
        try assertThrows(services, service: "Heater", expected)
        XCTAssertEqual(expected.message, "Service not found: Heater")
    }

    func testTwoServicesWithTheSameNameAreAmbiguous() throws {
        let services: [FakeService] = [.lightbulb("Light"), .lightbulb("Light"), .fan()]
        try assertThrows(services, service: "light",
                         .ambiguousService(accessory: "Ceiling Fan", candidates: candidates(Array(services.prefix(2)))))
    }

    func testNoAcceptableServiceUsesTodaysWording() throws {
        try assertThrows([.info()], .noControllableService)
        try assertThrows([], .noControllableService)
        try assertThrows([.info()], service: "Light", .noControllableService)
        XCTAssertEqual(AddressingError.noControllableService.message, "No controllable service")
    }

    func testServiceOfAnUnacceptableTypeCannotBeSelectedByID() throws {
        let info = FakeService.info()
        try assertThrows([info, .lightbulb()], service: info.id, .noControllableService)
    }

    // The fakes are shared with later features, so check they behave.
    func testFakeCharacteristicReadsAndRecordsWrites() async throws {
        let power = FakeCharacteristic.power(false)
        power.freshValue = true
        let read = try await power.read()
        XCTAssertEqual(read as? Bool, true)

        try await power.write(false)
        XCTAssertEqual(power.value as? Bool, false)
        XCTAssertEqual(power.writes.count, 1)

        power.error = NSError(domain: "test", code: 1)
        do {
            try await power.write(true)
            XCTFail("expected write to throw")
        } catch {
            XCTAssertEqual(power.writes.count, 1)
        }
    }
}
