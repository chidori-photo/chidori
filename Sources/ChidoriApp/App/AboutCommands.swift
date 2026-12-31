import AppKit
import SwiftUI

/// Replaces the standard "About" menu item, so that the About window also says when this
/// version was made, what is new in it and which backups it can open (decision 0018).
public struct AboutCommands: Commands {
    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About chidori") {
                NSApplication.shared.orderFrontStandardAboutPanel(options: AppBuild.current.aboutPanel(
                    info: Bundle.main.infoDictionary ?? [:], catalogNumber: AppEnvironment.catalogNumber))
            }
        }
    }
}

extension AppBuild {
    /// What macOS's own About panel shows below the app's name.
    ///
    /// - Parameter info: The app's `Info.plist`. The plain executable that `swift run`
    ///   starts has none.
    func aboutPanel(info: [String: Any], catalogNumber: Int) -> [NSApplication.AboutPanelOptionKey: Any] {
        let catalog = "Catalog v\(catalogNumber), as in the names of backups"
        // The comma means "and": it is the release, and it has a version.
        guard self == .release, let version = info["CFBundleShortVersionString"] as? String else {
            return Self.aboutPanel(version: "Development build", credits: AttributedString(catalog))
        }
        var credits = AttributedString()
        // `scripts/build-app.sh` writes it. An app that was made without it leaves out this line.
        if let text = info["ChidoriReleaseDate"] as? String, let date = try? Date(text, strategy: .iso8601) {
            credits += AttributedString(date.formatted(date: .long, time: .shortened) + "\n")
        }
        credits += AttributedString(catalog + "\n")
        var news = AttributedString("What's New in \(version)")
        news.link = URL(string: "https://github.com/nledford/chidori/releases/tag/v\(version)")
        credits += news
        return Self.aboutPanel(version: version, credits: credits)
    }

    private static func aboutPanel(
        version: String, credits: AttributedString
    ) -> [NSApplication.AboutPanelOptionKey: Any] {
        // The panel shows the credits exactly as they are: without these, they would be black
        // also in dark mode, and on the left. It gives links their color itself.
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let text = NSMutableAttributedString(credits)
        text.addAttributes(
            [.font: NSFont.role(.small), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered],
            range: NSRange(location: 0, length: text.length))
        return [
            // AppKit puts "Version" before a number, but not before "Development build".
            .applicationVersion: version,
            // By default it adds the build number in parentheses, which for us is the version
            // again; an empty string leaves that out.
            .version: "",
            .credits: text,
        ]
    }
}
