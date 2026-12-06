import Foundation

#if targetEnvironment(macCatalyst)
import AppKit
#endif

// MARK: - AppKit Bridge (Mac Catalyst)

#if targetEnvironment(macCatalyst)
class AppKitBridge: NSObject {
    static let shared = AppKitBridge()
    private var observer: AnyObject?

    func setup() {
        // Use method swizzling to intercept applicationShouldTerminateAfterLastWindowClosed
        swizzleTerminationMethod()

        // Also observe window close to prevent termination
        observeWindowClose()

        // Note: Don't set activation policy here - AppDelegate.makeRegularApp() already did it
        // Setting it again could interfere with the app's state
    }

    private func swizzleTerminationMethod() {
        // Get the NSApplication's delegate class
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject,
              let delegate = app.value(forKey: "delegate") else { return }

        let delegateClass: AnyClass = type(of: delegate as AnyObject)

        // Add our implementation of applicationShouldTerminateAfterLastWindowClosed
        let selector = NSSelectorFromString("applicationShouldTerminateAfterLastWindowClosed:")

        // Check if method already exists
        if class_getInstanceMethod(delegateClass, selector) == nil {
            // Add the method
            let imp = imp_implementationWithBlock({ (_: AnyObject, _: AnyObject) -> Bool in
                return false
            } as @convention(block) (AnyObject, AnyObject) -> Bool)

            let types = "c@:@" // returns BOOL, takes id self, SEL _cmd, id sender
            class_addMethod(delegateClass, selector, imp, types)
        } else {
            // Replace existing method
            let imp = imp_implementationWithBlock({ (_: AnyObject, _: AnyObject) -> Bool in
                return false
            } as @convention(block) (AnyObject, AnyObject) -> Bool)

            if let method = class_getInstanceMethod(delegateClass, selector) {
                method_setImplementation(method, imp)
            }
        }
    }

    private func observeWindowClose() {
        // Listen for NSWindow close notifications
        let notificationName = NSNotification.Name("NSWindowWillCloseNotification")
        observer = NotificationCenter.default.addObserver(
            forName: notificationName,
            object: nil,
            queue: .main
        ) { notification in
            // Prevent default close behavior by keeping app alive
            log("Window closing, app will continue running")
        }
    }

    private func setActivationPolicy(regular: Bool) {
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject else { return }

        // 0 = NSApplicationActivationPolicyRegular (normal app with menu bar)
        // 1 = NSApplicationActivationPolicyAccessory (no dock icon, no menu bar)
        // 2 = NSApplicationActivationPolicyProhibited (background only)
        let policy = regular ? 0 : 1

        let selector = NSSelectorFromString("setActivationPolicy:")
        guard let method = class_getInstanceMethod(type(of: app), selector) else { return }

        typealias SetPolicyFunc = @convention(c) (AnyObject, Selector, Int) -> Void
        let imp = method_getImplementation(method)
        let setPolicy = unsafeBitCast(imp, to: SetPolicyFunc.self)
        setPolicy(app, selector, policy)
    }

    func setDockIconVisible(_ visible: Bool) {
        // Note: We always keep the app as a "regular" app so it appears in App Switcher
        // The dock icon visibility is controlled separately via NSApp.setActivationPolicy
        // However, macOS ties dock icon to activation policy, so we have limited options:
        // - Regular (0): Dock icon + menu bar + app switcher
        // - Accessory (1): No dock icon, menu bar only when frontmost, still in app switcher
        //
        // For now, we respect the user's choice but warn that hiding dock affects behavior
        if visible {
            setActivationPolicy(regular: true)
        } else {
            // Accessory mode: no dock icon but still appears in App Switcher (Cmd+Tab)
            // Menu bar only shows when app window is frontmost
            setActivationPolicy(regular: false)
        }
    }

    func activateApp() {
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject else { return }

        // Activate the app and bring to front
        let activateSelector = NSSelectorFromString("activateIgnoringOtherApps:")
        if app.responds(to: activateSelector) {
            app.perform(activateSelector, with: true)
        }
    }

    func unhideApp() {
        guard let nsApp = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = nsApp.value(forKey: "sharedApplication") as? NSObject else { return }

        // Unhide the application
        let unhideSelector = NSSelectorFromString("unhide:")
        if app.responds(to: unhideSelector) {
            app.perform(unhideSelector, with: nil)
        }
    }
}
#endif
