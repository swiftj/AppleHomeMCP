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
| `App/` | `AppDelegate`, `SceneDelegate` |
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

## Building

```bash
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO build
```

This checks compilation only. An unsigned build aborts at launch on its first HomeKit call (TCC), so running the app, including a stdio smoke test, needs a build signed with a profile that carries the HomeKit entitlement. Build and run from Xcode with "My Mac (Mac Catalyst)" for that.

Three compiler warnings predate the fork: `NSLock` use in an async context in `CameraManager.swift`, and an unmutated `var` in `SetupViewController.swift`.

## Key Files

- `AppleHomeMCP/MCP/MCPServer.swift` - tool definitions and dispatch
- `AppleHomeMCP/HomeKit/HomeKitManager.swift` - device listing, state and control
- `AppleHomeMCP/AppleHomeMCP.entitlements` - HomeKit entitlement
- `AppleHomeMCP/Info.plist` - app configuration
- `ROADMAP.md` - scope and build order for the fork
