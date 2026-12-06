# AppleHomeMCP

Native macOS HomeKit integration for AI assistants via the Model Context Protocol (MCP). Fork of coalsi/HomeMCPBridge, HomeKit-only (the Govee and Scrypted plugins were removed). The plan for the fork is in `ROADMAP.md`.

## Important Notes

**This is an MCP-only interface.** The app exposes HomeKit data and controls as MCP tools. It does NOT contain automation logic; the AI client handles all decision-making.

**Do not call tools that write to real devices while testing.** Ask the user to test by hand.

**Do not change signing settings, the bundle identifier or entitlements without asking.**

## Architecture

- Mac Catalyst app (runs on macOS), sources under `AppleHomeMCP/`
- MCP server speaks JSON-RPC over stdin/stdout; the settings window and menu bar item run in the same process
- The server starts only after HomeKit has delivered its homes

| Folder | Contents |
| --- | --- |
| `App/` | `AppDelegate`, `SceneDelegate`, `LaunchResponsibility` |
| `Core/` | HomeKit-free logic, unit-tested with `swift test` |
| `MCP/` | `MCPServer`: tool list and dispatch |
| `HomeKit/` | `HomeKitManager`, `CameraManager`, `DeviceSummary` |
| `Events/` | `MotionSensorManager`, `ContactSensorManager`, `MCPPostManager` |
| `UI/` | View controllers, sidebar, `MenuBarManager`, `AppKitBridge` |
| `Support/` | `ActivityLog`, `SettingsManager` |

`main.swift` holds only the `UIApplicationMain` call. The project uses a folder-synchronized group: new files under `AppleHomeMCP/` join the target automatically, and `Info.plist` and the entitlements file are excluded from it in `project.pbxproj`.

## MCP Tools

- `list_devices`, `get_device_state`, `control_device`, `list_rooms`, `list_homes`
- `list_cameras`, `capture_snapshot`
- `list_motion_sensors`, `get_motion_state`, `subscribe_events`, `get_pending_events`

## MCPPost

Broadcasts motion, occupancy, doorbell and contact events to an HTTP endpoint configured in the MCPPost tab. Payload format is in the README.

## Building and testing

```bash
# Compile check, no signing needed
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO build

# Unit tests for the HomeKit-free core (AppleHomeMCP/Core), no signing needed
swift test

# Signed build with the team set in the project, then a read-only stdio smoke test
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' -allowProvisioningUpdates build
scripts/smoke.py
```

- An unsigned build compiles but aborts at launch on its first HomeKit call (TCC). Only a build signed with a profile carrying the HomeKit entitlement can run.
- `AppleHomeMCP/Core` must stay free of HomeKit, UIKit and AppKit imports: it is compiled into the app and also into the SwiftPM target `AppleHomeCore` (see `Package.swift`), which is how it gets tested. Tests live in `Tests/AppleHomeCoreTests`.
- macOS holds the *launching* process responsible for HomeKit access, so a binary started by a shell or MCP client would be killed. `App/LaunchResponsibility.swift` re-executes the app with responsibility disclaimed before anything touches HomeKit; it is called first thing in `main.swift`. Do not move HomeKit access ahead of it.
- `scripts/smoke.py` only calls read-only tools. Keep it that way.
- Signing currently uses a free Personal Team, whose profiles expire after 7 days; rebuild when the app stops launching.

Three compiler warnings predate the fork: `NSLock` use in an async context in `CameraManager.swift`, and an unmutated `var` in `SetupViewController.swift`.

## Key Files

- `AppleHomeMCP/MCP/MCPServer.swift` - tool definitions and dispatch
- `AppleHomeMCP/HomeKit/HomeKitManager.swift` - device listing, state and control
- `AppleHomeMCP/AppleHomeMCP.entitlements` - HomeKit entitlement
- `AppleHomeMCP/Info.plist` - app configuration
- `ROADMAP.md` - scope and build order for the fork
