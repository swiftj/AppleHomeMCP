import Foundation

/// Makes the app its own "responsible process" when an MCP client launches it.
///
/// macOS attributes privacy-protected access, HomeKit included, to the process
/// responsible for an app, which for a binary started by a terminal or an MCP
/// client is that parent. The parent has no HomeKit usage description, so TCC
/// kills this app on its first HomeKit call. Re-executing with responsibility
/// disclaimed makes TCC judge this app by its own Info.plist and entitlements,
/// exactly as when it is opened from Finder. stdin, stdout and the process id
/// are kept, so the MCP client sees nothing.
///
/// The two `responsibility_*` functions are system-private (libquarantine);
/// if either is missing the app carries on without re-executing.
enum LaunchResponsibility {
    private static let marker = "APPLEHOMEMCP_DISCLAIMED"

    private typealias GetResponsiblePid = @convention(c) (pid_t) -> pid_t
    private typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    static func disclaimIfNeeded() {
        // Already re-executed once: never loop.
        guard getenv(marker) == nil else { return }

        let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let getSymbol = dlsym(defaultHandle, "responsibility_get_pid_responsible_for_pid"),
              let setSymbol = dlsym(defaultHandle, "responsibility_spawnattrs_setdisclaim") else { return }
        let responsiblePid = unsafeBitCast(getSymbol, to: GetResponsiblePid.self)
        let setDisclaim = unsafeBitCast(setSymbol, to: SetDisclaim.self)

        // Opened from Finder, the Dock or Xcode: already responsible for itself.
        guard responsiblePid(getpid()) != getpid() else { return }
        guard let path = Bundle.main.executablePath else { return }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETEXEC)) == 0,
              setDisclaim(&attributes, 1) == 0 else { return }

        var environment = ProcessInfo.processInfo.environment
        environment[marker] = "1"
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { envp.forEach { free($0) } }

        // With POSIX_SPAWN_SETEXEC this replaces the current process and only returns on failure.
        let status = posix_spawn(nil, path, nil, &attributes, CommandLine.unsafeArgv, envp)
        FileHandle.standardError.write("Could not re-launch with responsibility disclaimed: \(String(cString: strerror(status)))\n".data(using: .utf8)!)
    }
}
