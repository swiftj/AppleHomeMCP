import Foundation
import UIKit

/// The app has no interface: it is an MCP server on stdin/stdout. It is still a UIKit app,
/// because HomeKit exists on the Mac only for Catalyst, and only serves device reads and
/// writes to an app in the foreground state. `HeadlessWindow` keeps the one scene UIKit
/// insists on invisible.
class AppDelegate: UIResponder, UIApplicationDelegate {
    let homeKit = HomeKitManager.shared
    let server = MCPServer()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        log("AppleHomeMCP starting...")
        HeadlessWindow.install()

        // Start serving once HomeKit has delivered its homes
        homeKit.waitUntilReady {
            log("HomeKit initialized with \(self.homeKit.deviceCount) devices")

            MotionSensorManager.shared.subscribeToEvents()
            ContactSensorManager.shared.subscribeToEvents()

            DispatchQueue.global(qos: .userInitiated).async {
                self.server.run()
                // stdin closed: the client is gone, and there is no window to quit from.
                log("stdin closed, exiting")
                exit(0)
            }
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // No scene delegate and no storyboard: the scene connects with nothing in it.
        UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    }
}
