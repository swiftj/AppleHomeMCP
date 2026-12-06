import XCTest
@testable import AppleHomeCore

@MainActor
final class TVAccessTests: XCTestCase {
    private enum T {
        static func uuid(_ short: String) -> String {
            String(repeating: "0", count: 8 - short.count) + short + "-0000-1000-8000-0026BB765291"
        }
        static let television = uuid("D8"), inputSource = uuid("D9"), speaker = uuid("113")
        static let active = uuid("B0"), activeIdentifier = uuid("E7"), configuredName = uuid("E3")
        static let remoteKey = uuid("E1"), identifier = uuid("E6"), isConfigured = uuid("D6")
        static let inputSourceType = uuid("DB"), currentVisibility = uuid("135")
        static let volumeSelector = uuid("EA"), volume = uuid("119"), mute = uuid("11A")
        static let volumeControlType = uuid("E9")
    }

    private struct Rig {
        let tv: Television
        let home: FakeHome
        let accessory: FakeAccessory
        let active: FakeCharacteristic
        let activeIdentifier: FakeCharacteristic
        let remoteKey: FakeCharacteristic
        let volumeSelector: FakeCharacteristic
        let volume: FakeCharacteristic
        let mute: FakeCharacteristic
    }

    override func setUp() {
        super.setUp()
        CharacteristicAccess.readBackDelay = 0
    }

    private func input(_ name: String, id: Int, configuredName: String? = nil, hidden: Bool = false, type: Int = 3) -> FakeService {
        FakeService(name, type: T.inputSource, characteristics: [
            FakeCharacteristic(T.identifier, value: id, metadata: .init(format: "uint32")),
            FakeCharacteristic(T.configuredName, value: configuredName ?? "", metadata: .init(format: "string")),
            FakeCharacteristic(T.isConfigured, value: 1, metadata: .init(format: "uint8")),
            FakeCharacteristic(T.inputSourceType, value: type, metadata: .init(format: "uint8")),
            FakeCharacteristic(T.currentVisibility, value: hidden ? 1 : 0, metadata: .init(format: "uint8"))
        ])
    }

    private func rig(inputs: [FakeService]? = nil, withSpeaker: Bool = true, absoluteVolume: Bool = true,
                     keys: [Int]? = nil) -> Rig {
        let active = FakeCharacteristic(T.active, value: 0, metadata: .init(format: "uint8", validValues: [0, 1]))
        let activeIdentifier = FakeCharacteristic(T.activeIdentifier, value: 2, metadata: .init(format: "uint32"))
        let remoteKey = FakeCharacteristic(T.remoteKey, properties: .init(readable: false, writable: true, notifying: false),
                                           metadata: .init(format: "uint8", validValues: keys))
        let selector = FakeCharacteristic(T.volumeSelector, properties: .init(readable: false, writable: true, notifying: false),
                                          metadata: .init(format: "uint8"))
        let volume = FakeCharacteristic(T.volume, value: 20,
                                        properties: .init(readable: true, writable: absoluteVolume, notifying: true),
                                        metadata: .init(format: "uint8", minimum: 0, maximum: 100, step: 1))
        let mute = FakeCharacteristic(T.mute, value: false, metadata: .init(format: "bool"))
        var services = [FakeService("TV", type: T.television, isPrimary: true,
                                    characteristics: [active, activeIdentifier, remoteKey])]
        services += inputs ?? [input("HDMI 1", id: 1), input("HDMI 2", id: 2, configuredName: "Apple TV"),
                               input("HDMI 3", id: 3, hidden: true)]
        if withSpeaker {
            services.append(FakeService("Speaker", type: T.speaker, characteristics: [
                selector, volume, mute, FakeCharacteristic(T.volumeControlType, value: 3, metadata: .init(format: "uint8"))
            ]))
        }
        let room = FakeRoom("Living Room")
        let accessory = FakeAccessory("Living Room TV", room: room, services: services)
        let lamp = FakeAccessory("Lamp", room: room, services: [.lightbulb()])
        let home = FakeHome("Home", rooms: [room], accessories: [lamp, accessory])
        let tv = TVAccess.televisions(in: [home])[0]
        return Rig(tv: tv, home: home, accessory: accessory, active: active, activeIdentifier: activeIdentifier,
                   remoteKey: remoteKey, volumeSelector: selector, volume: volume, mute: mute)
    }

    // MARK: - Finding and reading

    func testFindsOnlyAccessoriesWithATelevisionService() throws {
        let r = rig()
        let found = TVAccess.televisions(in: [r.home])
        XCTAssertEqual(found.map(\.accessory.name), ["Living Room TV"])

        let lamp = ResolvedDevice(home: r.home, accessory: r.home.accessories[0], service: nil)
        XCTAssertThrowsError(try TVAccess.television(lamp)) { error in
            XCTAssertEqual((error as? TVError)?.message, "'Lamp' is not a television")
        }
        XCTAssertEqual(try TVAccess.television(r.tv.device).service.id, r.tv.service.id)
    }

    func testInputsUseConfiguredNameAndSortByIdentifier() {
        let inputs = TVAccess.inputs(of: rig().tv)
        XCTAssertEqual(inputs.map(\.name), ["HDMI 1", "Apple TV", "HDMI 3"])
        XCTAssertEqual(inputs.map(\.identifier), [1, 2, 3])
        XCTAssertEqual(inputs.map(\.hidden), [false, false, true])
        XCTAssertEqual(inputs[0].type, "hdmi")
    }

    func testSummaryReportsPowerAndActiveInput() {
        let r = rig()
        let summary = TVAccess.summary(r.tv)
        XCTAssertEqual(summary["name"] as? String, "Living Room TV")
        XCTAssertEqual(summary["room"] as? String, "Living Room")
        XCTAssertEqual(summary["power"] as? String, "off")
        XCTAssertEqual((summary["input"] as? [String: Any])?["name"] as? String, "Apple TV")
        r.active.value = 1
        XCTAssertEqual(TVAccess.summary(r.tv)["power"] as? String, "on")
    }

    func testStateReadsFreshAndDescribesSpeaker() async {
        let r = rig(keys: [4, 5, 8])
        r.active.freshValue = 1
        let state = await TVAccess.state(of: r.tv)
        XCTAssertEqual(state["power"] as? String, "on")
        XCTAssertEqual(state["values"] as? String, "fresh")
        XCTAssertEqual(state["activeIdentifier"] as? Int, 2)
        XCTAssertEqual((state["inputs"] as? [[String: Any]])?.count, 3)
        XCTAssertEqual(state["remoteKeys"] as? [String], ["arrow_up", "arrow_down", "select"])
        let speaker = state["speaker"] as? [String: Any]
        XCTAssertEqual(speaker?["volume"] as? Int, 20)
        XCTAssertEqual(speaker?["mute"] as? Bool, false)
        XCTAssertEqual(speaker?["canStep"] as? Bool, true)
        XCTAssertEqual(speaker?["canSetVolume"] as? Bool, true)
    }

    func testStateWithoutSpeakerSaysSo() async {
        let state = await TVAccess.state(of: rig(withSpeaker: false).tv)
        XCTAssertTrue(state["speaker"] is NSNull)
    }

    // MARK: - Power and input

    func testSetPowerWritesActiveAndReadsBack() async throws {
        let r = rig()
        let on = try await TVAccess.setPower(true, on: r.tv)
        XCTAssertEqual(r.active.writes.last as? Int, 1)
        XCTAssertEqual(on["power"] as? String, "on")
        XCTAssertEqual(on["confirmed"] as? Bool, true)
        XCTAssertEqual(on["previous"] as? Int, 0)
        _ = try await TVAccess.setPower(false, on: r.tv)
        XCTAssertEqual(r.active.writes.last as? Int, 0)
    }

    func testSetPowerOnUnreachableTVFails() async {
        let r = rig()
        r.accessory.isReachable = false
        do {
            _ = try await TVAccess.setPower(true, on: r.tv)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is CharacteristicError)
        }
        XCTAssertTrue(r.active.writes.isEmpty)
    }

    func testSetInputByNameIdentifierAndNumericString() async throws {
        let r = rig()
        let byName = try await TVAccess.setInput("apple tv", on: r.tv)
        XCTAssertEqual(r.activeIdentifier.writes.last as? Int, 2)
        XCTAssertEqual((byName["input"] as? [String: Any])?["name"] as? String, "Apple TV")
        _ = try await TVAccess.setInput(NSNumber(value: 3), on: r.tv)
        XCTAssertEqual(r.activeIdentifier.writes.last as? Int, 3)
        _ = try await TVAccess.setInput("1", on: r.tv)
        XCTAssertEqual(r.activeIdentifier.writes.last as? Int, 1)
    }

    func testSetInputUnknownListsWhatExists() async {
        let r = rig()
        do {
            _ = try await TVAccess.setInput("Netflix", on: r.tv)
            XCTFail("expected an error")
        } catch let error as TVError {
            XCTAssertEqual(error.message, "Input not found: Netflix")
            XCTAssertEqual((error.fields["inputs"] as? [[String: Any]])?.count, 3)
        } catch { XCTFail("\(error)") }
        XCTAssertTrue(r.activeIdentifier.writes.isEmpty)
    }

    func testSetInputAmbiguousNameAsksForIdentifier() async {
        let r = rig(inputs: [input("HDMI", id: 1), input("HDMI", id: 2)])
        do {
            _ = try await TVAccess.setInput("hdmi", on: r.tv)
            XCTFail("expected an error")
        } catch let error as TVError {
            XCTAssertEqual(error.message, "2 inputs match 'hdmi'; use the identifier")
        } catch { XCTFail("\(error)") }
    }

    func testSetInputOnATVWithoutInputsFails() async {
        let r = rig(inputs: [])
        do {
            _ = try await TVAccess.setInput("HDMI 1", on: r.tv)
            XCTFail("expected an error")
        } catch { XCTAssertEqual((error as? TVError)?.message, "'Living Room TV' has no selectable inputs") }
    }

    func testSetInputRejectsBooleans() async {
        do {
            _ = try await TVAccess.setInput(true, on: rig().tv)
            XCTFail("expected an error")
        } catch { XCTAssertEqual((error as? TVError)?.message, "'input' must be an input name or identifier") }
    }

    // MARK: - Remote keys

    func testSendKeyAcceptsNamesAndAliases() async throws {
        let r = rig()
        let result = try await TVAccess.sendKey("Up", to: r.tv)
        XCTAssertEqual(r.remoteKey.writes.last as? Int, 4)
        XCTAssertEqual(result["key"] as? String, "arrow_up")
        _ = try await TVAccess.sendKey("play-pause", to: r.tv)
        XCTAssertEqual(r.remoteKey.writes.last as? Int, 11)
        _ = try await TVAccess.sendKey("OK", to: r.tv)
        XCTAssertEqual(r.remoteKey.writes.last as? Int, 8)
    }

    func testSendKeyRepeats() async throws {
        let r = rig()
        let result = try await TVAccess.sendKey("down", count: 3, to: r.tv)
        XCTAssertEqual(r.remoteKey.writes.compactMap { $0 as? Int }, [5, 5, 5])
        XCTAssertEqual(result["count"] as? Int, 3)
    }

    func testSendKeyRefusesUnknownKeysAndKeysTheTVLacks() async {
        let r = rig(keys: [4, 5])
        for key in ["warp", "select"] {
            do {
                _ = try await TVAccess.sendKey(key, to: r.tv)
                XCTFail("expected an error")
            } catch let error as TVError {
                XCTAssertEqual(error.fields["validKeys"] as? [String], ["arrow_up", "arrow_down"])
            } catch { XCTFail("\(error)") }
        }
        XCTAssertTrue(r.remoteKey.writes.isEmpty)
    }

    func testSendKeyCountMustBeInRange() async {
        let r = rig()
        for count in [0, 21] {
            do {
                _ = try await TVAccess.sendKey("up", count: count, to: r.tv)
                XCTFail("expected an error")
            } catch { XCTAssertEqual((error as? TVError)?.message, "'count' must be between 1 and 20") }
        }
    }

    // MARK: - Volume

    func testVolumeStepsUseTheSelector() async throws {
        let r = rig()
        let up = try await TVAccess.setVolume("up", steps: 2, on: r.tv)
        XCTAssertEqual(r.volumeSelector.writes.compactMap { $0 as? Int }, [0, 0])
        XCTAssertEqual(up["steps"] as? Int, 2)
        _ = try await TVAccess.setVolume("Down", on: r.tv)
        XCTAssertEqual(r.volumeSelector.writes.last as? Int, 1)
    }

    func testVolumeSetAndMute() async throws {
        let r = rig()
        let set = try await TVAccess.setVolume("set", level: 35, on: r.tv)
        XCTAssertEqual(r.volume.writes.last as? Int, 35)
        XCTAssertEqual(set["confirmed"] as? Bool, true)
        _ = try await TVAccess.setVolume("mute", on: r.tv)
        XCTAssertEqual(r.mute.writes.last as? Bool, true)
        _ = try await TVAccess.setVolume("unmute", on: r.tv)
        XCTAssertEqual(r.mute.writes.last as? Bool, false)
    }

    func testVolumeSetOutOfRangeIsRefusedByTheDeviceMetadata() async {
        let r = rig()
        do {
            _ = try await TVAccess.setVolume("set", level: 150, on: r.tv)
            XCTFail("expected an error")
        } catch { XCTAssertTrue(error is CharacteristicError) }
        XCTAssertTrue(r.volume.writes.isEmpty)
    }

    func testVolumeErrors() async {
        let noSpeaker = rig(withSpeaker: false)
        let stepsOnly = rig(absoluteVolume: false)
        let cases: [(Television, String, Int?, String)] = [
            (noSpeaker.tv, "up", nil, "'Living Room TV' has no speaker"),
            (stepsOnly.tv, "set", 10, "'Living Room TV' has no absolute volume control (use up or down)"),
            (rig().tv, "set", nil, "'set' needs 'level' (0-100)"),
            (rig().tv, "louder", nil, "Unknown volume action 'louder'. Use up, down, set, mute or unmute")
        ]
        for (tv, action, level, message) in cases {
            do {
                _ = try await TVAccess.setVolume(action, level: level, on: tv)
                XCTFail("expected an error for \(action)")
            } catch { XCTAssertEqual((error as? TVError)?.message, message) }
        }
    }
}
