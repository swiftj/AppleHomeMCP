import Foundation

/// Why the safety gate refused something. Like `CharacteristicError`, it gives a message
/// and JSON-serialisable fields for the tool result.
struct SafetyRefusal: Error, LocalizedError {
    enum Reason: String, Equatable {
        /// The global mode does not let the tool's risk tier through.
        case modeTooLow
        /// A Secure request came without a device id.
        case secureDeviceIDRequired
        /// The device is not enabled for Secure control.
        case secureDeviceNotEnabled
        case batchTooLarge
        case temperatureOutOfRange
        case rateLimited
    }

    let reason: Reason
    let message: String
    /// Always holds `reason`; the rest depends on the reason.
    let fields: [String: Any]

    var errorDescription: String? { message }

    /// The refusal in the form tool handlers throw.
    var toolError: MCPToolError { MCPToolError(message, extra: fields) }
}

enum SafetyDecision {
    case allow
    case refuse(SafetyRefusal)

    var isAllowed: Bool {
        if case .allow = self { return true }
        return false
    }

    var refusal: SafetyRefusal? {
        if case .refuse(let refusal) = self { return refusal }
        return nil
    }

    /// Throws the refusal as an `MCPToolError`, so a handler can write `try decision.orThrow()`.
    func orThrow() throws {
        if let refusal { throw refusal.toolError }
    }
}

/// The safety gate's rules as pure functions of the settings.
///
/// - Read-only mode allows Read. Control mode allows Read and Control. Full mode allows
///   Read, Control and Configure.
/// - Secure needs both Full mode and the device's id in `secureDeviceIDs`. The mode is a
///   ceiling on the tier and Secure is the highest tier, so lowering the mode in the app
///   always switches Secure control off, whatever the allowlist holds.
/// - Every refusal says what would have to change and that settings change only in the app.
enum SafetyPolicy {
    /// Appended to every refusal.
    static let settingsNote = "Safety settings can be changed only in the AppleHomeMCP app on the Mac, never through a tool."

    /// Decides whether a tool of the given tier may run. `deviceID` is needed for Secure
    /// requests only and ignored otherwise.
    static func evaluate(settings: SafetySettings, tier: RiskTier, deviceID: String? = nil) -> SafetyDecision {
        guard tier == .secure else {
            if tier <= settings.mode.highestTier { return .allow }
            let required = SafetyMode.required(for: tier)
            return refuse(
                .modeTooLow,
                "Refused: the server is in \(settings.mode.displayName) mode, which does not allow \(name(tier)) actions. "
                    + "To allow this, the user must switch the mode to \(modesAllowing(tier)).",
                [
                    "riskTier": tier.rawValue,
                    "mode": settings.mode.rawValue,
                    "requiredMode": required.rawValue
                ]
            )
        }

        guard let deviceID, !deviceID.isEmpty else {
            return refuse(
                .secureDeviceIDRequired,
                "Refused: Secure actions (locks, garage doors, doors and alarms) need the device id, not a name. "
                    + "The device must also be enabled for Secure control by the user.",
                ["riskTier": tier.rawValue, "mode": settings.mode.rawValue]
            )
        }

        let modeAllows = settings.mode == .full
        let deviceEnabled = settings.isSecureEnabled(deviceID: deviceID)
        if modeAllows && deviceEnabled { return .allow }

        var changes: [String] = []
        if !deviceEnabled { changes.append("enable this device for Secure control") }
        if !modeAllows { changes.append("switch the mode to Full") }
        let cause: String
        if !modeAllows && !deviceEnabled {
            cause = "the server is in \(settings.mode.displayName) mode and this device is not enabled for Secure control"
        } else if !modeAllows {
            cause = "the server is in \(settings.mode.displayName) mode, which does not allow Secure actions"
        } else {
            cause = "this device is not enabled for Secure control (locks, garage doors, doors and alarms are off until enabled one by one)"
        }
        return refuse(
            modeAllows ? .secureDeviceNotEnabled : .modeTooLow,
            "Refused: \(cause). To allow this, the user must \(changes.joined(separator: " and ")).",
            [
                "riskTier": tier.rawValue,
                "mode": settings.mode.rawValue,
                "requiredMode": SafetyMode.full.rawValue,
                "deviceId": deviceID,
                "deviceEnabled": deviceEnabled
            ]
        )
    }

    /// True when the app must ask on the Mac before carrying out a call of this tier.
    static func requiresMacConfirmation(settings: SafetySettings, tier: RiskTier) -> Bool {
        tier == .secure && settings.confirmOnMac
    }

    /// Checks the number of devices one batch call targets against `devicesPerBatch`.
    static func checkBatch(settings: SafetySettings, deviceCount: Int) -> SafetyDecision {
        let limit = settings.limits.devicesPerBatch
        if deviceCount <= limit { return .allow }
        return refuse(
            .batchTooLarge,
            "Refused: this call targets \(deviceCount) devices and the limit is \(limit) per batch. "
                + "Split it into smaller batches, or the user can raise the limit.",
            ["deviceCount": deviceCount, "devicesPerBatch": limit]
        )
    }

    /// Checks a target temperature against the climate safe range, ends included.
    static func checkTargetTemperature(settings: SafetySettings, celsius: Double) -> SafetyDecision {
        let range = settings.climate
        if range.contains(celsius) { return .allow }
        var fields: [String: Any] = [
            "minTargetCelsius": range.minTargetCelsius,
            "maxTargetCelsius": range.maxTargetCelsius
        ]
        if celsius.isFinite {
            fields["requestedCelsius"] = celsius
            fields["nearestAllowedCelsius"] = min(max(celsius, range.minTargetCelsius), range.maxTargetCelsius)
        }
        return refuse(
            .temperatureOutOfRange,
            "Refused: a target of \(format(celsius)) °C is outside the safe range of \(format(range.minTargetCelsius)) to \(format(range.maxTargetCelsius)) °C. "
                + "Choose a value inside the range, or the user can widen the range.",
            fields
        )
    }

    // MARK: - Helpers

    /// Builds a refusal, adding the fields and the closing sentence every refusal carries.
    static func refuse(_ reason: SafetyRefusal.Reason, _ message: String, _ fields: [String: Any]) -> SafetyDecision {
        var all = fields
        all["reason"] = reason.rawValue
        all["settingsChangeOnlyInApp"] = true
        return .refuse(SafetyRefusal(reason: reason, message: message + " " + settingsNote, fields: all))
    }

    private static func name(_ tier: RiskTier) -> String {
        tier.rawValue.prefix(1).uppercased() + tier.rawValue.dropFirst()
    }

    private static func modesAllowing(_ tier: RiskTier) -> String {
        SafetyMode.allCases
            .filter { tier <= $0.highestTier }
            .map(\.displayName)
            .joined(separator: " or ")
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(value)
    }
}
