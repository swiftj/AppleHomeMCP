import XCTest
@testable import AppleHomeCore

final class SafetySettingsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SafetySettingsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func decode(_ json: String) throws -> SafetySettings {
        try JSONDecoder().decode(SafetySettings.self, from: Data(json.utf8))
    }

    private func store(containing text: String) throws -> SafetySettingsStore {
        let url = directory.appendingPathComponent("safety.json")
        try Data(text.utf8).write(to: url)
        return SafetySettingsStore(url: url)
    }

    // MARK: - Defaults

    func testDefaults() {
        let settings = SafetySettings()
        XCTAssertEqual(settings, SafetySettings.defaults)
        XCTAssertEqual(settings.mode, .full)
        XCTAssertTrue(settings.secureDeviceIDs.isEmpty)
        XCTAssertFalse(settings.confirmOnMac)
        XCTAssertEqual(settings.limits.writesPerMinute, 30)
        XCTAssertEqual(settings.limits.devicesPerBatch, 25)
        XCTAssertEqual(settings.climate.minTargetCelsius, 10)
        XCTAssertEqual(settings.climate.maxTargetCelsius, 30)
    }

    func testLockedDownIsReadOnlyWithNoSecureDevices() {
        let settings = SafetySettings.lockedDown
        XCTAssertEqual(settings.mode, .readOnly)
        XCTAssertTrue(settings.secureDeviceIDs.isEmpty)
        XCTAssertTrue(settings.confirmOnMac)
    }

    func testInitialisersNormaliseBadValues() {
        let limits = SafetyLimits(writesPerMinute: -5, devicesPerBatch: -1)
        XCTAssertEqual(limits.writesPerMinute, 0)
        XCTAssertEqual(limits.devicesPerBatch, 0)

        let range = ClimateSafeRange(minTargetCelsius: 28, maxTargetCelsius: 12)
        XCTAssertEqual(range.minTargetCelsius, 12)
        XCTAssertEqual(range.maxTargetCelsius, 28)
    }

    func testModeCeilings() {
        XCTAssertEqual(SafetyMode.readOnly.highestTier, .read)
        XCTAssertEqual(SafetyMode.control.highestTier, .control)
        XCTAssertEqual(SafetyMode.full.highestTier, .secure)
        XCTAssertEqual(SafetyMode.required(for: .read), .readOnly)
        XCTAssertEqual(SafetyMode.required(for: .control), .control)
        XCTAssertEqual(SafetyMode.required(for: .configure), .full)
        XCTAssertEqual(SafetyMode.required(for: .secure), .full)
    }

    // MARK: - Decoding

    func testEmptyObjectDecodesToDefaults() throws {
        XCTAssertEqual(try decode("{}"), SafetySettings.defaults)
    }

    func testMissingKeysTakeDefaultsAtEveryLevel() throws {
        let settings = try decode(#"{"mode":"control","limits":{"writesPerMinute":5},"climate":{"maxTargetCelsius":25}}"#)
        XCTAssertEqual(settings.mode, .control)
        XCTAssertTrue(settings.secureDeviceIDs.isEmpty)
        XCTAssertFalse(settings.confirmOnMac)
        XCTAssertEqual(settings.limits.writesPerMinute, 5)
        XCTAssertEqual(settings.limits.devicesPerBatch, 25)
        XCTAssertEqual(settings.climate.minTargetCelsius, 10)
        XCTAssertEqual(settings.climate.maxTargetCelsius, 25)
    }

    func testUnknownKeysAreIgnored() throws {
        let settings = try decode(#"{"mode":"readOnly","somethingNew":[1,2,3]}"#)
        XCTAssertEqual(settings.mode, .readOnly)
    }

    func testInvalidValuesAreRejected() {
        XCTAssertThrowsError(try decode(#"{"mode":"everything"}"#))
        XCTAssertThrowsError(try decode(#"{"mode":3}"#))
        XCTAssertThrowsError(try decode(#"{"secureDeviceIds":"all"}"#))
        XCTAssertThrowsError(try decode(#"{"confirmOnMac":"no"}"#))
        XCTAssertThrowsError(try decode(#"{"limits":{"writesPerMinute":-1}}"#))
        XCTAssertThrowsError(try decode(#"{"limits":{"devicesPerBatch":-1}}"#))
        XCTAssertThrowsError(try decode(#"{"climate":{"minTargetCelsius":35}}"#))
        XCTAssertThrowsError(try decode(#"{"climate":{"minTargetCelsius":25,"maxTargetCelsius":20}}"#))
    }

    func testEncodingRoundTripsAndSortsDeviceIDs() throws {
        let settings = SafetySettings(
            mode: .control,
            secureDeviceIDs: ["B-2", "A-1"],
            confirmOnMac: true,
            limits: SafetyLimits(writesPerMinute: 10, devicesPerBatch: 5),
            climate: ClimateSafeRange(minTargetCelsius: 16, maxTargetCelsius: 24.5)
        )
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(SafetySettings.self, from: data), settings)

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["secureDeviceIds"] as? [String], ["A-1", "B-2"])
        XCTAssertEqual(object["mode"] as? String, "control")
    }

    func testDictionaryIsValidJSONAndMatchesTheFileKeys() throws {
        let settings = SafetySettings(secureDeviceIDs: ["B-2", "A-1"])
        let dictionary = settings.dictionary
        XCTAssertTrue(JSONSerialization.isValidJSONObject(dictionary))
        XCTAssertEqual(dictionary["secureDeviceIds"] as? [String], ["A-1", "B-2"])
        let data = try JSONSerialization.data(withJSONObject: dictionary)
        XCTAssertEqual(try JSONDecoder().decode(SafetySettings.self, from: data), settings)
    }

    // MARK: - Store

    func testMissingFileLoadsDefaultsWithoutCreatingIt() {
        let url = directory.appendingPathComponent("absent.json")
        let result = SafetySettingsStore(url: url).load()
        XCTAssertEqual(result.settings, SafetySettings.defaults)
        XCTAssertEqual(result.source, .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testSaveThenLoadRoundTripsAndCreatesTheFolder() throws {
        let url = directory.appendingPathComponent("nested/deeper/safety.json")
        let store = SafetySettingsStore(url: url)
        let settings = SafetySettings(mode: .control, secureDeviceIDs: ["LOCK-1"], confirmOnMac: true)
        try store.save(settings)

        let result = store.load()
        XCTAssertEqual(result.settings, settings)
        XCTAssertEqual(result.source, .file)
    }

    func testSaveReplacesTheOldFileAndLeavesNothingElseBehind() throws {
        let url = directory.appendingPathComponent("safety.json")
        let store = SafetySettingsStore(url: url)
        try store.save(SafetySettings(secureDeviceIDs: ["LOCK-1"]))
        try store.save(SafetySettings(mode: .readOnly))

        XCTAssertEqual(store.load().settings, SafetySettings(mode: .readOnly))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["safety.json"])
    }

    func testOldFileWithFewerKeysStillLoads() throws {
        let result = try store(containing: #"{"mode":"full","secureDeviceIds":["LOCK-1"]}"#).load()
        XCTAssertEqual(result.source, .file)
        XCTAssertEqual(result.settings, SafetySettings(secureDeviceIDs: ["LOCK-1"]))
    }

    func testCorruptFilesFallBackToLockedDown() throws {
        let damaged = [
            "",
            "not json",
            #"{"mode":"full","secureDeviceIds":["LOCK-1"]"#,
            "[]",
            "null",
            #"{"mode":"FULL"}"#,
            #"{"mode":"full","secureDeviceIds":{"LOCK-1":true}}"#,
            #"{"mode":"full","secureDeviceIds":["LOCK-1"],"limits":{"writesPerMinute":-1}}"#,
            #"{"mode":"full","secureDeviceIds":["LOCK-1"],"climate":{"minTargetCelsius":40,"maxTargetCelsius":5}}"#
        ]
        for text in damaged {
            let store = try store(containing: text)
            let result = store.load()
            XCTAssertEqual(result.settings, SafetySettings.lockedDown, "for \(text)")
            guard case .corrupt(let reason) = result.source else {
                XCTFail("expected corrupt for \(text), got \(result.source)")
                continue
            }
            XCTAssertFalse(reason.isEmpty)
            // The fallback refuses every write, whatever the file used to allow.
            XCTAssertFalse(SafetyPolicy.evaluate(settings: result.settings, tier: .control).isAllowed)
            XCTAssertFalse(SafetyPolicy.evaluate(settings: result.settings, tier: .secure, deviceID: "LOCK-1").isAllowed)
            // Loading must not repair or overwrite the damaged file.
            XCTAssertEqual(try Data(contentsOf: store.url), Data(text.utf8))
        }
    }

    func testUnreadableFileFallsBackToLockedDown() throws {
        // A folder where the file should be: it exists but cannot be read as data.
        let url = directory.appendingPathComponent("safety.json", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let result = SafetySettingsStore(url: url).load()
        XCTAssertEqual(result.settings, SafetySettings.lockedDown)
        guard case .corrupt = result.source else {
            return XCTFail("expected corrupt, got \(result.source)")
        }
    }
}
