#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// The keys of a keyboard in the United States that rate or label photos, and another one.
enum TypedKey: String, CaseIterable {
    case zero = "0", one = "1", two = "2", three = "3", four = "4", five = "5", x = "x"
    case six = "6", seven = "7", eight = "8", nine = "9", p = "p", u = "u"
    case c = "c"

    private var code: UInt16 {
        switch self {
        case .zero: 29
        case .one: 18
        case .two: 19
        case .three: 20
        case .four: 21
        case .five: 23
        case .x: 7
        case .six: 22
        case .seven: 26
        case .eight: 28
        case .nine: 25
        case .p: 35
        case .u: 32
        case .c: 8
        }
    }

    private var withShift: String {
        switch self {
        case .zero: ")"
        case .one: "!"
        case .two: "@"
        case .three: "#"
        case .four: "$"
        case .five: "%"
        case .x: "X"
        case .six: "^"
        case .seven: "&"
        case .eight: "*"
        case .nine: "("
        case .p: "P"
        case .u: "U"
        case .c: "C"
        }
    }

    @MainActor
    func event(
        _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow? = nil, isRepeat: Bool = false,
        at time: TimeInterval? = nil
    ) throws -> NSEvent {
        // As macOS does: Shift changes both texts, Caps Lock only that of a letter.
        let typed = modifiers.contains(.shift) || modifiers.contains(.capsLock) && self.rawValue.first?.isLetter == true
            ? withShift : rawValue
        return try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: time ?? ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: typed,
            charactersIgnoringModifiers: modifiers.contains(.shift) ? withShift : rawValue, isARepeat: isRepeat,
            keyCode: code))
    }
}

@MainActor
extension HostedApp {
    /// Presses a key as macOS handles it: the Photo menu first, then what has the keyboard.
    ///
    /// - Parameter time: When the user pressed it, in seconds since the Mac started, if that was earlier.
    func press(
        _ key: TypedKey, _ modifiers: NSEvent.ModifierFlags = [], in other: NSWindow? = nil, isRepeat: Bool = false,
        at time: TimeInterval? = nil
    ) throws {
        let window = other ?? window
        let event = try key.event(modifiers, in: window, isRepeat: isRepeat, at: time)
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        let menu = NSHostingMenu(rootView: PhotoMenuItems(model: model))
        menu.update()
        if !menu.performKeyEquivalent(with: event) {
            window.firstResponder?.keyDown(with: event)
        }
    }

    /// Presses a key that goes to the photos at once. `press` asks a menu first, and SwiftUI draws the window
    /// when it makes that.
    func pressAtOnce(_ key: TypedKey, _ modifiers: NSEvent.ModifierFlags = [], at time: TimeInterval? = nil) throws {
        let event = try key.event(modifiers, in: window, at: time)
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        window.firstResponder?.keyDown(with: event)
    }

    func focusPhotos(in place: PhotoPlace = .grid) throws {
        let view: NSView = switch place {
        case .grid: try grid()
        case .filmstrip: try #require(filmstrip)
        case .loupe: try #require(largePhoto)
        }
        try #require(window.makeFirstResponder(view))
    }
}

@MainActor
extension AppModel {
    /// The ratings of these photos in the catalog.
    func savedRatings(_ ids: [Int64]) throws -> [Rating] {
        let items = try #require(environment).catalogStore.mediaItems(ids: ids)
        return try ids.map { id in try #require(items.first { $0.id == id }).rating }
    }

    /// The same by name, only for those that have one.
    func savedRatings() throws -> [String: Rating] {
        let ids = try #require(folderContents).snapshot.itemIDs
        let items = try #require(environment).catalogStore.mediaItems(ids: ids)
        return Dictionary(uniqueKeysWithValues: items.filter { $0.rating != .unrated }.map { ($0.displayName, $0.rating) })
    }

    /// The color labels of these photos in the catalog.
    func savedLabels(_ ids: [Int64]) throws -> [ChidoriDomain.Label?] {
        let items = try #require(environment).catalogStore.mediaItems(ids: ids)
        return try ids.map { id in try #require(items.first { $0.id == id }).colorLabel }
    }

    /// The same by name, only for those that have one.
    func savedLabels() throws -> [String: ChidoriDomain.Label] {
        let ids = try #require(folderContents).items.map(\.id)
        let items = try #require(environment).catalogStore.mediaItems(ids: ids)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.colorLabel.map { (item.displayName, $0) } })
    }

    func itemID(_ name: String) throws -> Int64 {
        try #require(folderContents?.items.first { $0.displayName == name }, "\(name)").id
    }

    func rate(_ rating: Rating, goesOn: Bool = false) async {
        rateSelectedPhotos(rating, goesOn: goesOn)
        await newestChange?.value
    }

    func removeRatings() throws {
        try seed(savedRatings().mapValues { _ in .unrated })
    }

    /// Gives these photos a rating at once, without the window.
    func seed(_ ratings: [String: Rating]) throws {
        let writer = try #require(environment?.catalogStore as? any CatalogWriter)
        let items = try #require(folderContents).items
        for (name, rating) in ratings {
            let item = try #require(items.first { $0.displayName == name })
            let rated = try writer.setMediaItemRatings([item], rating: rating).items
            showReadItems(rated)
        }
    }
}
#endif
