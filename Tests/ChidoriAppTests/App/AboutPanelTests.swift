// Covers features/app/releases.feature.
import AppKit
import Testing
@testable import ChidoriApp

/// What the About panel shows, as plain values.
private struct ShownAbout {
    let version: String?
    let credits: NSAttributedString

    init(_ build: AppBuild, _ info: [String: Any]) throws {
        let options = build.aboutPanel(info: info, catalogNumber: 16)
        version = options[.applicationVersion] as? String
        credits = try #require(options[.credits] as? NSAttributedString)
    }

    var lines: [String] { credits.string.components(separatedBy: "\n") }

    /// Each link with its text.
    var links: [String: URL] {
        var found: [String: URL] = [:]
        credits.enumerateAttribute(.link, in: NSRange(location: 0, length: credits.length)) { link, range, _ in
            if let link = link as? URL { found[credits.attributedSubstring(from: range).string] = link }
        }
        return found
    }
}

private let news = ["What's New in 0.3.1": URL(string: "https://github.com/nledford/chidori/releases/tag/v0.3.1")!]

@Test func aReleaseSaysWhenItWasMadeAndWhatIsNew() throws {
    let about = try ShownAbout(
        .release, ["CFBundleShortVersionString": "0.3.1", "ChidoriReleaseDate": "2027-01-05T19:00:00Z"])
    // January 5, 2027, 19:00 UTC, in this Mac's own time zone and format.
    let made = Date(timeIntervalSince1970: 1_799_175_600).formatted(date: .long, time: .shortened)
    #expect(about.version == "0.3.1")
    #expect(about.lines == [made, "Catalog v16, as in the names of backups", "What's New in 0.3.1"])
    #expect(about.links == news)
}

@Test(arguments: [nil, "", "@RELEASE_DATE@"])
func aReleaseWithoutItsDateLeavesThatLineOut(date: String?) throws {
    var info = ["CFBundleShortVersionString": "0.3.1"]
    info["ChidoriReleaseDate"] = date
    let about = try ShownAbout(.release, info)
    #expect(about.lines == ["Catalog v16, as in the names of backups", "What's New in 0.3.1"])
    #expect(about.links == news)
}

/// Only a release has a version, whatever an Info.plist says.
@Test(arguments: [[:], ["CFBundleShortVersionString": "0.3.1", "ChidoriReleaseDate": "2027-01-05T19:00:00Z"]])
func aDevelopmentBuildHasNeitherDateNorLink(info: [String: String]) throws {
    let about = try ShownAbout(.development, info)
    #expect(about.version == "Development build")
    #expect(about.lines == ["Catalog v16, as in the names of backups"])
    #expect(about.links.isEmpty)
}
