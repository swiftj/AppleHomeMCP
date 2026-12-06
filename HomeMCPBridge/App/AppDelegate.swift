import Foundation
import UIKit

#if targetEnvironment(macCatalyst)
import AppKit
#endif

// MARK: - App Delegate

class AppDelegate: UIResponder, UIApplicationDelegate {
    let homeKit = HomeKitManager.shared
    let server = MCPServer()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        log("HomeMCPBridge v2.0.0 starting...")

        #if targetEnvironment(macCatalyst)
        // CRITICAL: Set activation policy to Regular immediately so app appears in app switcher
        // This must happen before any UI is shown
        makeRegularApp()
        #endif

        // Start serving once HomeKit has delivered its homes
        homeKit.waitUntilReady {
            log("HomeKit initialized with \(self.homeKit.deviceCount) devices")

            // Subscribe to motion and contact events after HomeKit is ready
            MotionSensorManager.shared.subscribeToEvents()
            ContactSensorManager.shared.subscribeToEvents()
            log("Motion and contact event subscriptions initialized")

            // Start MCP server on background thread
            DispatchQueue.global(qos: .userInitiated).async {
                self.server.run()
            }
        }

        return true
    }

    #if targetEnvironment(macCatalyst)
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        // Window was closed - don't quit, just update state
        MenuBarManager.shared.windowClosed()
    }

    /// Makes the app a regular macOS app that appears in the Dock and App Switcher
    private func makeRegularApp() {
        guard let nsAppClass = NSClassFromString("NSApplication"),
              let sharedApp = nsAppClass.value(forKey: "sharedApplication") as? NSObject else {
            return
        }

        // NSApplicationActivationPolicyRegular = 0 (normal app with dock icon and menu bar)
        // NSApplicationActivationPolicyAccessory = 1 (no dock icon, menu bar only when active)
        // NSApplicationActivationPolicyProhibited = 2 (background only, no UI)
        let regularPolicy = 0

        let selector = NSSelectorFromString("setActivationPolicy:")
        if sharedApp.responds(to: selector) {
            // Use NSInvocation-style call for Int parameter
            typealias SetPolicyFunc = @convention(c) (NSObject, Selector, Int) -> Bool
            let method = class_getInstanceMethod(type(of: sharedApp), selector)!
            let impl = method_getImplementation(method)
            let setPolicy = unsafeBitCast(impl, to: SetPolicyFunc.self)
            _ = setPolicy(sharedApp, selector, regularPolicy)
            log("Set app to regular activation policy (appears in Dock/App Switcher)")
        }

        // Also activate the app to bring it to front
        let activateSelector = NSSelectorFromString("activateIgnoringOtherApps:")
        if sharedApp.responds(to: activateSelector) {
            sharedApp.perform(activateSelector, with: true)
        }
    }
    #endif

    // This is called by the NSApplicationDelegate bridge to prevent quitting when window closes
    @objc func applicationShouldTerminateAfterLastWindowClosed(_ sender: Any) -> Bool {
        return false
    }
}
