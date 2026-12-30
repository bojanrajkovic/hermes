import MobileShell
import SwiftUI

/// The iPhone and iPad app's entry point. Everything it shows is in the package's
/// `MobileShell` target.
@main
struct HermesMobileApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup { RootView() }
    }
}
