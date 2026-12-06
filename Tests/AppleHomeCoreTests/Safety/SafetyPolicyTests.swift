import XCTest
@testable import AppleHomeCore

final class SafetyPolicyTests: XCTestCase {
    private func settings(_ mode: SafetyMode, secure: Set<String> = [], confirmOnMac: Bool = false) -> SafetySettings {
        SafetySettings(mode: mode, secureDeviceIDs: secure, confirmOnMac: confirmOnMac)
    }

    /// Asserts a refusal and returns it, checking what every refusal must carry.
    private func refusal(_ decision: SafetyDecision, file: StaticString = #filePath, line: UInt = #line) -> SafetyRefusal? {
        guard let refusal = decision.refusal else {
            XCTFail("expected a refusal", file: file, line: line)
            return nil
        }
        XCTAssertFalse(decision.isAllowed, file: file, line: line)
        XCTAssertTrue(refusal.message.hasPrefix("Refused: "), file: file, line: line)
        XCTAssertTrue(refusal.message.contains("only in the AppleHomeMCP app"), refusal.message, file: file, line: line)
        XCTAssertTrue(refusal.message.contains("never through a tool"), refusal.message, file: file, line: line)
        XCTAssertEqual(refusal.fields["reason"] as? String, refusal.reason.rawValue, file: file, line: line)
        XCTAssertEqual(refusal.fields["settingsChangeOnlyInApp"] as? Bool, true, file: file, line: line)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(refusal.fields), file: file, line: line)
        XCTAssertEqual(refusal.errorDescription, refusal.message, file: file, line: line)
        return refusal
    }

    // MARK: - Mode against tier

    func testModeMatrixForNonSecureTiers() {
        let expected: [(SafetyMode, RiskTier, Bool)] = [
            (.readOnly, .read, true), (.readOnly, .control, false), (.readOnly, .configure, false),
            (.control, .read, true), (.control, .control, true), (.control, .configure, false),
            (.full, .read, true), (.full, .control, true), (.full, .configure, true)
        ]
        for (mode, tier, allowed) in expected {
            let decision = SafetyPolicy.evaluate(settings: settings(mode), tier: tier)
            XCTAssertEqual(decision.isAllowed, allowed, "\(mode) \(tier)")
            XCTAssertEqual(decision.refusal == nil, allowed, "\(mode) \(tier)")
        }
    }

    func testNonSecureTiersIgnoreTheDeviceIDAndAllowlist() {
        XCTAssertTrue(SafetyPolicy.evaluate(settings: settings(.control), tier: .control, deviceID: "LAMP-1").isAllowed)
        XCTAssertFalse(SafetyPolicy.evaluate(settings: settings(.readOnly, secure: ["LAMP-1"]), tier: .control, deviceID: "LAMP-1").isAllowed)
    }

    func testReadOnlyRefusalOfControlNamesTheModesThatAllowIt() throws {
        let refusal = try XCTUnwrap(refusal(SafetyPolicy.evaluate(settings: settings(.readOnly), tier: .control)))
        XCTAssertEqual(refusal.reason, .modeTooLow)
        XCTAssertTrue(refusal.message.contains("Read-only mode"), refusal.message)
        XCTAssertTrue(refusal.message.contains("Control actions"), refusal.message)
        XCTAssertTrue(refusal.message.contains("switch the mode to Control or Full"), refusal.message)
        XCTAssertEqual(refusal.fields["riskTier"] as? String, "control")
        XCTAssertEqual(refusal.fields["mode"] as? String, "readOnly")
        XCTAssertEqual(refusal.fields["requiredMode"] as? String, "control")
    }

    func testRefusalOfConfigureNamesFullMode() throws {
        for mode in [SafetyMode.readOnly, .control] {
            let refusal = try XCTUnwrap(refusal(SafetyPolicy.evaluate(settings: settings(mode), tier: .configure)))
            XCTAssertEqual(refusal.reason, .modeTooLow)
            XCTAssertTrue(refusal.message.contains("switch the mode to Full"), refusal.message)
            XCTAssertFalse(refusal.message.contains("Control or Full"), refusal.message)
            XCTAssertEqual(refusal.fields["requiredMode"] as? String, "full")
        }
    }

    // MARK: - Secure

    func testDefaultSettingsRefuseEverySecureRequest() throws {
        let defaults = SafetySettings.defaults
        for id in ["LOCK-1", "GARAGE-1", "ALARM-1", "anything"] {
            let refusal = try XCTUnwrap(refusal(SafetyPolicy.evaluate(settings: defaults, tier: .secure, deviceID: id)))
            XCTAssertEqual(refusal.reason, .secureDeviceNotEnabled)
            XCTAssertEqual(refusal.fields["deviceId"] as? String, id)
            XCTAssertEqual(refusal.fields["deviceEnabled"] as? Bool, false)
            XCTAssertTrue(refusal.message.contains("enable this device for Secure control"), refusal.message)
            XCTAssertFalse(refusal.message.contains("switch the mode"), refusal.message)
        }
        XCTAssertFalse(SafetyPolicy.evaluate(settings: defaults, tier: .secure).isAllowed)
    }

    func testEnablingOneDeviceAllowsOnlyThatDevice() throws {
        let enabled = settings(.full, secure: ["LOCK-1"])
        XCTAssertTrue(SafetyPolicy.evaluate(settings: enabled, tier: .secure, deviceID: "LOCK-1").isAllowed)

        for other in ["LOCK-2", "lock-1", "LOCK-1 ", "LOCK", ""] {
            XCTAssertFalse(SafetyPolicy.evaluate(settings: enabled, tier: .secure, deviceID: other).isAllowed, other)
        }
        let refusal = try XCTUnwrap(refusal(SafetyPolicy.evaluate(settings: enabled, tier: .secure, deviceID: "LOCK-2")))
        XCTAssertEqual(refusal.reason, .secureDeviceNotEnabled)
    }

    func testSecureNeedsTheDeviceID() throws {
        let enabled = settings(.full, secure: ["LOCK-1", ""])
        for id in [nil, ""] as [String?] {
            let refusal = try XCTUnwrap(refusal(SafetyPolicy.evaluate(settings: enabled, tier: .secure, deviceID: id)))
            XCTAssertEqual(refusal.reason, .secureDeviceIDRequired)
            XCTAssertTrue(refusal.message.contains("device id, not a name"), refusal.message)
            XCTAssertNil(refusal.fields["deviceId"])
        }
    }

    func testSecureNeedsFullModeEvenForAnEnabledDevice() throws {
        for mode in [SafetyMode.readOnly, .control] {
            let refusal = try XCTUnwrap(refusal(SafetyPolicy.evaluate(settings: settings(mode, secure: ["LOCK-1"]), tier: .secure, deviceID: "LOCK-1")))
            XCTAssertEqual(refusal.reason, .modeTooLow)
            XCTAssertEqual(refusal.fields["deviceEnabled"] as? Bool, true)
            XCTAssertEqual(refusal.fields["requiredMode"] as? String, "full")
            XCTAssertEqual(refusal.fields["mode"] as? String, mode.rawValue)
            XCTAssertTrue(refusal.message.contains("switch the mode to Full"), refusal.message)
            XCTAssertFalse(refusal.message.contains("enable this device"), refusal.message)
        }
    }

    func testSecureRefusalListsBothChangesWhenBothAreNeeded() throws {
        let refusal = try XCTUnwrap(refusal(SafetyPolicy.evaluate(settings: settings(.control), tier: .secure, deviceID: "LOCK-1")))
        XCTAssertEqual(refusal.reason, .modeTooLow)
        XCTAssertEqual(refusal.fields["deviceEnabled"] as? Bool, false)
        XCTAssertTrue(refusal.message.contains("enable this device for Secure control and switch the mode to Full"), refusal.message)
    }

    func testLockedDownSettingsRefuseEverythingButRead() {
        let lockedDown = SafetySettings.lockedDown
        XCTAssertTrue(SafetyPolicy.evaluate(settings: lockedDown, tier: .read).isAllowed)
        for tier in [RiskTier.control, .configure, .secure] {
            XCTAssertFalse(SafetyPolicy.evaluate(settings: lockedDown, tier: tier, deviceID: "LOCK-1").isAllowed)
        }
    }

    // MARK: - Confirmation

    func testMacConfirmationAppliesToSecureOnlyAndOnlyWhenSwitchedOn() {
        let on = settings(.full, secure: ["LOCK-1"], confirmOnMac: true)
        XCTAssertTrue(SafetyPolicy.requiresMacConfirmation(settings: on, tier: .secure))
        for tier in [RiskTier.read, .control, .configure] {
            XCTAssertFalse(SafetyPolicy.requiresMacConfirmation(settings: on, tier: tier))
        }
        XCTAssertFalse(SafetyPolicy.requiresMacConfirmation(settings: settings(.full, secure: ["LOCK-1"]), tier: .secure))
    }

    // MARK: - Batch size

    func testBatchLimitBoundaries() throws {
        let defaults = SafetySettings.defaults
        XCTAssertTrue(SafetyPolicy.checkBatch(settings: defaults, deviceCount: 0).isAllowed)
        XCTAssertTrue(SafetyPolicy.checkBatch(settings: defaults, deviceCount: 25).isAllowed)

        let refusal = try XCTUnwrap(refusal(SafetyPolicy.checkBatch(settings: defaults, deviceCount: 26)))
        XCTAssertEqual(refusal.reason, .batchTooLarge)
        XCTAssertEqual(refusal.fields["deviceCount"] as? Int, 26)
        XCTAssertEqual(refusal.fields["devicesPerBatch"] as? Int, 25)

        let none = SafetySettings(limits: SafetyLimits(devicesPerBatch: 0))
        XCTAssertFalse(SafetyPolicy.checkBatch(settings: none, deviceCount: 1).isAllowed)
    }

    // MARK: - Climate

    func testTargetTemperatureBoundaries() throws {
        let defaults = SafetySettings.defaults
        for celsius in [10.0, 10.5, 21, 30] {
            XCTAssertTrue(SafetyPolicy.checkTargetTemperature(settings: defaults, celsius: celsius).isAllowed, "\(celsius)")
        }

        let low = try XCTUnwrap(refusal(SafetyPolicy.checkTargetTemperature(settings: defaults, celsius: 9.9)))
        XCTAssertEqual(low.reason, .temperatureOutOfRange)
        XCTAssertEqual(low.fields["requestedCelsius"] as? Double, 9.9)
        XCTAssertEqual(low.fields["nearestAllowedCelsius"] as? Double, 10)
        XCTAssertEqual(low.fields["minTargetCelsius"] as? Double, 10)
        XCTAssertEqual(low.fields["maxTargetCelsius"] as? Double, 30)
        XCTAssertTrue(low.message.contains("9.9 °C is outside the safe range of 10 to 30 °C"), low.message)

        let high = try XCTUnwrap(refusal(SafetyPolicy.checkTargetTemperature(settings: defaults, celsius: 30.5)))
        XCTAssertEqual(high.fields["nearestAllowedCelsius"] as? Double, 30)
    }

    func testNonFiniteTargetTemperatureIsRefusedWithValidFields() throws {
        for celsius in [Double.nan, .infinity, -.infinity] {
            let refusal = try XCTUnwrap(refusal(SafetyPolicy.checkTargetTemperature(settings: .defaults, celsius: celsius)))
            XCTAssertNil(refusal.fields["requestedCelsius"])
        }
    }

    // MARK: - Reaching the client

    func testRefusalBecomesAnErrorToolResult() throws {
        let decision = SafetyPolicy.evaluate(settings: .defaults, tier: .secure, deviceID: "LOCK-1")
        XCTAssertThrowsError(try decision.orThrow()) { error in
            let toolError = error as? MCPToolError
            XCTAssertEqual(toolError?.message, decision.refusal?.message)
            XCTAssertEqual(toolError?.extra["reason"] as? String, "secureDeviceNotEnabled")
        }
        XCTAssertNoThrow(try SafetyDecision.allow.orThrow())

        let result = MCPToolResult.failure(try XCTUnwrap(decision.refusal).toolError)
        XCTAssertEqual(result["isError"] as? Bool, true)
        let text = try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(body["success"] as? Bool, false)
        XCTAssertEqual(body["reason"] as? String, "secureDeviceNotEnabled")
        XCTAssertEqual(body["deviceId"] as? String, "LOCK-1")
        XCTAssertEqual(body["error"] as? String, decision.refusal?.message)
    }
}
