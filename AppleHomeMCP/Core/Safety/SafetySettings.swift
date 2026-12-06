import Foundation

/// The global ceiling on what tools may do. Chosen in the app and shown in the menu bar.
///
/// - readOnly: only Read tools run.
/// - control: Read and Control tools run.
/// - full: Read, Control and Configure tools run; Secure tools run too, but only for
///   devices enabled one by one (see `SafetySettings.secureDeviceIDs`).
enum SafetyMode: String, Codable, CaseIterable {
    case readOnly
    case control
    case full

    /// The highest risk tier this mode lets through. For `full` that is `secure`,
    /// which still needs the per-device allowlist.
    var highestTier: RiskTier {
        switch self {
        case .readOnly: return .read
        case .control: return .control
        case .full: return .secure
        }
    }

    /// The name the app shows for the mode.
    var displayName: String {
        switch self {
        case .readOnly: return "Read-only"
        case .control: return "Control"
        case .full: return "Full"
        }
    }

    /// The least permissive mode that lets a tier through.
    static func required(for tier: RiskTier) -> SafetyMode {
        switch tier {
        case .read: return .readOnly
        case .control: return .control
        case .configure, .secure: return .full
        }
    }
}

/// Caps on how much one client can change in a short time.
struct SafetyLimits: Codable, Equatable {
    static let defaultWritesPerMinute = 30
    static let defaultDevicesPerBatch = 25

    /// Writes allowed in any sliding one-minute window. Zero refuses every write.
    var writesPerMinute: Int
    /// Devices one batch call may target. Zero refuses every batch.
    var devicesPerBatch: Int

    /// Negative values are raised to zero.
    init(writesPerMinute: Int = SafetyLimits.defaultWritesPerMinute,
         devicesPerBatch: Int = SafetyLimits.defaultDevicesPerBatch) {
        self.writesPerMinute = max(0, writesPerMinute)
        self.devicesPerBatch = max(0, devicesPerBatch)
    }

    private enum CodingKeys: String, CodingKey {
        case writesPerMinute, devicesPerBatch
    }

    /// Missing keys take their defaults. A negative value makes the file invalid
    /// rather than being read as "no limit".
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let writes = try container.decodeIfPresent(Int.self, forKey: .writesPerMinute) ?? SafetyLimits.defaultWritesPerMinute
        let devices = try container.decodeIfPresent(Int.self, forKey: .devicesPerBatch) ?? SafetyLimits.defaultDevicesPerBatch
        guard writes >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .writesPerMinute, in: container, debugDescription: "writesPerMinute must not be negative")
        }
        guard devices >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .devicesPerBatch, in: container, debugDescription: "devicesPerBatch must not be negative")
        }
        self.writesPerMinute = writes
        self.devicesPerBatch = devices
    }
}

/// The range a target temperature must stay within, in degrees Celsius, both ends included.
struct ClimateLimits: Codable, Equatable {
    /// Low enough for a frost-protection setback, high enough to keep pipes from freezing.
    static let defaultMinTargetCelsius = 10.0
    /// Well below the 38 °C a HomeKit thermostat accepts.
    static let defaultMaxTargetCelsius = 30.0

    var minTargetCelsius: Double
    var maxTargetCelsius: Double

    /// The two values are stored in order, whichever way round they are given.
    init(minTargetCelsius: Double = ClimateLimits.defaultMinTargetCelsius,
         maxTargetCelsius: Double = ClimateLimits.defaultMaxTargetCelsius) {
        self.minTargetCelsius = min(minTargetCelsius, maxTargetCelsius)
        self.maxTargetCelsius = max(minTargetCelsius, maxTargetCelsius)
    }

    func contains(_ celsius: Double) -> Bool {
        celsius >= minTargetCelsius && celsius <= maxTargetCelsius
    }

    private enum CodingKeys: String, CodingKey {
        case minTargetCelsius, maxTargetCelsius
    }

    /// Missing keys take their defaults. A minimum above the maximum makes the file invalid.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let low = try container.decodeIfPresent(Double.self, forKey: .minTargetCelsius) ?? ClimateLimits.defaultMinTargetCelsius
        let high = try container.decodeIfPresent(Double.self, forKey: .maxTargetCelsius) ?? ClimateLimits.defaultMaxTargetCelsius
        guard low <= high else {
            throw DecodingError.dataCorruptedError(forKey: .minTargetCelsius, in: container, debugDescription: "minTargetCelsius must not be above maxTargetCelsius")
        }
        self.minTargetCelsius = low
        self.maxTargetCelsius = high
    }
}

/// Everything the safety gate is configured with. Changed only in the app, never through a tool.
struct SafetySettings: Codable, Equatable {
    var mode: SafetyMode
    /// Ids of the locks, garage doors, doors and alarms that `control_secure_device` may operate.
    /// Compared exactly, so store the ids as the device listing reports them.
    var secureDeviceIDs: Set<String>
    /// Show a dialog on the Mac for each Secure action, refusing on timeout.
    var confirmOnMac: Bool
    var limits: SafetyLimits
    var climate: ClimateLimits

    init(mode: SafetyMode = .full,
         secureDeviceIDs: Set<String> = [],
         confirmOnMac: Bool = false,
         limits: SafetyLimits = SafetyLimits(),
         climate: ClimateLimits = ClimateLimits()) {
        self.mode = mode
        self.secureDeviceIDs = secureDeviceIDs
        self.confirmOnMac = confirmOnMac
        self.limits = limits
        self.climate = climate
    }

    /// A fresh install: Read, Control and Configure on, no device enabled for Secure control.
    static let defaults = SafetySettings()

    /// What the server runs with when the settings file exists but cannot be trusted:
    /// read-only, no device enabled for Secure control, confirmation on. Never more
    /// permissive than anything the file could have held.
    static let lockedDown = SafetySettings(mode: .readOnly, secureDeviceIDs: [], confirmOnMac: true)

    func isSecureEnabled(deviceID: String) -> Bool {
        secureDeviceIDs.contains(deviceID)
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case secureDeviceIDs = "secureDeviceIds"
        case confirmOnMac, limits, climate
    }

    /// Missing keys take the values of `defaults`, so files written by older versions keep
    /// loading. A key that is present but invalid (an unknown mode, a wrong type) throws.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(SafetyMode.self, forKey: .mode) ?? SafetySettings.defaults.mode
        secureDeviceIDs = Set(try container.decodeIfPresent([String].self, forKey: .secureDeviceIDs) ?? [])
        confirmOnMac = try container.decodeIfPresent(Bool.self, forKey: .confirmOnMac) ?? false
        limits = try container.decodeIfPresent(SafetyLimits.self, forKey: .limits) ?? SafetyLimits()
        climate = try container.decodeIfPresent(ClimateLimits.self, forKey: .climate) ?? ClimateLimits()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode, forKey: .mode)
        try container.encode(secureDeviceIDs.sorted(), forKey: .secureDeviceIDs)
        try container.encode(confirmOnMac, forKey: .confirmOnMac)
        try container.encode(limits, forKey: .limits)
        try container.encode(climate, forKey: .climate)
    }

    /// The settings as a JSON object for `get_safety_settings`.
    var dictionary: [String: Any] {
        [
            "mode": mode.rawValue,
            "secureDeviceIds": secureDeviceIDs.sorted(),
            "confirmOnMac": confirmOnMac,
            "limits": [
                "writesPerMinute": limits.writesPerMinute,
                "devicesPerBatch": limits.devicesPerBatch
            ],
            "climate": [
                "minTargetCelsius": climate.minTargetCelsius,
                "maxTargetCelsius": climate.maxTargetCelsius
            ]
        ]
    }
}

extension ClimateLimits {
    /// The same limits in the form the climate planner takes (`ClimateControl.plan`).
    var safeRange: ClimateSafeRange {
        ClimateSafeRange(minimumCelsius: minTargetCelsius, maximumCelsius: maxTargetCelsius)
    }
}
