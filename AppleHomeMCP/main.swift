import Foundation
import HomeKit
import UIKit

#if targetEnvironment(macCatalyst)
import AppKit
#endif

/// AppleHomeMCP: a HomeKit MCP server over stdin/stdout, with no interface of its own.

// MARK: - Main

// Prints the tool table for the README and exits. Touches neither HomeKit nor UIKit,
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
