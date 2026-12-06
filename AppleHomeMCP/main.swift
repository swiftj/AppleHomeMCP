import Foundation
import HomeKit
import UIKit

#if targetEnvironment(macCatalyst)
import AppKit
#endif

/// AppleHomeMCP - Native macOS Menu Bar App for HomeKit MCP Server
///
/// Features:
/// - Menu bar icon with status (on Mac Catalyst)
/// - Status window showing activity log
/// - Native HomeKit access
/// - MCP protocol over stdio (for Claude Code integration)

// MARK: - Main

// Prints the tool table for the README and exits. Touches neither HomeKit nor the UI,
// so it also works in an unsigned build.
if CommandLine.arguments.contains("--tools-markdown") {
    print(MCPServer.toolsMarkdown())
    exit(0)
}

// Must run before anything touches HomeKit.
LaunchResponsibility.disclaimIfNeeded()

UIApplicationMain(
    CommandLine.argc,
    CommandLine.unsafeArgv,
    nil,
    NSStringFromClass(AppDelegate.self)
)
