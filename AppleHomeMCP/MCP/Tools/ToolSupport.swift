import Foundation
import HomeKit

/// What the tool files share: device resolution, error translation, and the audit
/// (rate limit and change log) every write goes through.
enum ToolSupport {
    /// Resolves the device a call addresses. `service` is left to the caller, which may
    /// match it against every service rather than only the controllable ones.
    @MainActor
    static func resolve(_ arguments: [String: Any]) throws -> ResolvedDevice {
        var addressing = arguments
        addressing.removeValue(forKey: "service")
        return try HomeKitManager.shared.deviceResolver().resolve(DeviceSelector(arguments: addressing))
    }

    /// Runs `body` on the main actor and turns core errors into tool errors.
    static func perform<T>(_ body: @MainActor () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw toolError(error)
        }
    }

    static func toolError(_ error: Error) -> MCPToolError {
        switch error {
        case let error as MCPToolError: return error
        case let error as AddressingError: return MCPToolError(error.message, extra: error.fields)
        case let error as CharacteristicError: return MCPToolError(error.message, extra: error.fields)
        case let error as SecureControlError: return MCPToolError(error.message, extra: error.fields)
        case let error as SafetyRefusal: return error.toolError
        default: return MCPToolError(error.localizedDescription)
        }
    }

    // MARK: - Write audit

    /// Every write the server makes or refuses, as JSON Lines in Application Support.
    static let changeLog: ChangeLog = {
        let folder = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("AppleHomeMCP", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return ChangeLog(url: folder.appendingPathComponent("changes.jsonl"))
    }()

    /// Writes per minute across all tools; set APPLEHOMEMCP_WRITES_PER_MINUTE to change it.
    static let limiter = WriteRateLimiter(
        limit: ProcessInfo.processInfo.environment["APPLEHOMEMCP_WRITES_PER_MINUTE"].flatMap(Int.init) ?? 60)

    /// Runs one write under the rate limit and records the outcome in the change log.
    /// `body` returns the result of `CharacteristicAccess.write` (or the same keys).
    static func audited(tool: String, arguments: [String: Any], characteristic: String?,
                        _ body: @MainActor () async throws -> [String: Any]) async throws -> [String: Any] {
        do {
            try limiter.acquire().orThrow()
            let result = try await body()
            record(ChangeLogEntry(
                time: Date(), tool: tool,
                deviceID: result["id"] as? String, deviceName: result["device"] as? String,
                service: result["service"] as? String,
                characteristic: result["characteristic"] as? String ?? characteristic,
                oldValue: JSONScalar(any: result["previous"]) ?? .null,
                newValue: JSONScalar(any: result["requested"]) ?? .null,
                result: .success))
            return result
        } catch {
            let translated = toolError(error)
            // A HomeKit error means the write was attempted; anything else was stopped before the device.
            let attempted = !(error is MCPToolError || error is AddressingError || error is CharacteristicError
                || error is SecureControlError || error is SafetyRefusal)
            record(ChangeLogEntry(
                time: Date(), tool: tool,
                deviceID: arguments["id"] as? String, deviceName: arguments["name"] as? String,
                characteristic: characteristic,
                newValue: JSONScalar(any: arguments["value"]) ?? .null,
                result: attempted ? .failed : .refused, error: translated.message))
            throw translated
        }
    }

    private static func record(_ entry: ChangeLogEntry) {
        do {
            try changeLog.append(entry)
        } catch {
            log("Change log write failed: \(error.localizedDescription)")
        }
    }
}
