import Foundation
import Testing

extension Trait where Self == ConditionTrait {
    /// For a test of where macOS puts things beside or above the right panel.
    ///
    /// macOS 27.0.1, which GitHub's Mac has, does that in another way than 27.4: the buttons above the
    /// panel have other distances, and some windows with the panel are laid out later or never. chidori is
    /// made for the maintainer's Mac, which has 27.4, and there these tests run as before. On GitHub they
    /// run again by themselves once its macOS is as new (#1328).
    static var likeOnTheMaintainersMac: Self {
        .enabled(
            if: ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 4, patchVersion: 0)),
            "macOS before 27.4 lays out the right panel in another way (#1328)")
    }
}
