import AppKit
import SwiftUI

/// Replaces the standard "About" menu item, so that the About window also shows
/// the catalog number (decision 0018).
public struct AboutCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About chidori") {
                // AppKit's own About panel puts "Version" before this text. By
                // default it adds the build number in parentheses, which for us
                // is the version again; an empty string leaves that out.
                NSApplication.shared.orderFrontStandardAboutPanel(options: [
                    .applicationVersion: AppBuild.current.versionText(
                        version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                        catalogNumber: AppEnvironment.catalogNumber
                    ),
                    .version: "",
                ])
            }
        }
    }
}
