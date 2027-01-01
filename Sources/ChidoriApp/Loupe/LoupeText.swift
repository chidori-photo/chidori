import Foundation
import ChidoriDomain
import ChidoriServices

/// What Loupe view says about a photo.
enum LoupeText {
    /// For VoiceOver: the name, the date, the rating and the color label.
    static func description(of item: MediaItem, labels: ColorLabelText) -> String {
        let kind = LibrarySummaryText.mediaItemText(item)
        return labels.accessibilityLabel(
            parts: [item.displayName, kind, item.captureDate.map(date), RatingText.spoken(item.rating)].compactMap { $0 },
            label: item.colorLabel
        )
    }

    /// Where a photo is among all that the view shows, from 1.
    static func position(_ position: Int, of total: Int) -> String {
        "\(position.formatted()) of \(total.formatted())"
    }

    /// For VoiceOver, as the value of the photo and when that changes.
    static func zoom(_ level: ZoomLevel) -> String {
        level == .fit ? "Zoomed to fit" : "Zoomed to \(short(level))"
    }

    /// What the menu item and the button for a level say.
    static func zoomTitle(_ level: ZoomLevel) -> String {
        "Zoom to \(short(level))"
    }

    static func short(_ level: ZoomLevel) -> String {
        level == .fit ? "Fit" : "\(level.rawValue)%"
    }

    /// The date is stored as if the camera's clock showed UTC, so it is read that way too.
    static func date(_ milliseconds: Int64) -> String {
        var style = Date.FormatStyle(date: .long, time: .shortened)
        style.timeZone = .gmt
        return Date(timeIntervalSince1970: Double(milliseconds) / 1_000).formatted(style)
    }

    /// Why a photo can't be shown, and what helps if something does, in the tooltip of a thumbnail.
    /// Nil if there is nothing more to show.
    static func message(for error: LargePhotoError) -> String? {
        reason(for: error).map { [$0, advice(for: error)].compactMap(\.self).joined(separator: " ") }
    }

    /// The same for a thumbnail, which can also lack the tool that reads videos.
    static func message(for failure: ThumbnailFailure) -> String? {
        switch failure {
        case .photo(let error): message(for: error)
        case .noFFmpeg:
            "FFmpeg, which chidori needs for videos, is missing. Install it with Homebrew, then choose Check for Changes."
        }
    }

    /// The reason in a word or two, for the line below a thumbnail. None is wider than "Unsupported", so each has
    /// room below the smallest one (The Full Line Rule in docs/design/grid.md).
    static func state(for failure: ThumbnailFailure) -> String {
        switch failure {
        // "FFmpeg missing" has no room in the filmstrip, and reads as if the file were missing.
        case .noFFmpeg: "No FFmpeg"
        case .photo(let error):
            switch error {
            case .missing: "Missing"
            case .disconnected: "NAS away"
            case .tooSlow: "Too slow"
            case .unreadable: "Unreadable"
            case .damaged: "Damaged"
            case .unsupported: "Unsupported"
            case .tooLarge: "Too large"
            case .noMemory: "No memory"
            case .showThumbnail: unavailable
            }
        }
    }

    /// Only if nobody knows why.
    static let unavailable = "Unavailable"

    /// The same for the line in Loupe view. Without the advice to try again where that has a button for it.
    static func messageBelowPhoto(for error: LargePhotoError) -> String? {
        error != .disconnected && canTryAgain(after: error) ? reason(for: error) : message(for: error)
    }

    private static func reason(for error: LargePhotoError) -> String? {
        switch error {
        case .missing: "The file is missing."
        case .disconnected: "The NAS doesn't answer."
        case .tooSlow: "The file took too long to load."
        case .unreadable: "The file couldn't be read."
        case .damaged: "The file is damaged."
        case .unsupported: "chidori can't show this kind of file."
        case .tooLarge: "The photo is too large to show."
        case .noMemory: "There isn't enough memory to show the photo."
        case .showThumbnail: nil
        }
    }

    /// Names only commands that exist, by their title (`LibraryIndexAction`, `TryAgainMenuItem`).
    private static func advice(for error: LargePhotoError) -> String? {
        switch error {
        case .missing: "Put it back, then choose Check for Changes."
        // `AppModel.recover` sees to that.
        case .disconnected: "chidori tries again by itself."
        case .tooSlow, .unreadable, .noMemory: "Right-click it and choose Try Again."
        case .damaged, .unsupported, .tooLarge, .showThumbnail: nil
        }
    }

    /// Whether the same file could load the next time.
    static func canTryAgain(after error: LargePhotoError) -> Bool {
        switch error {
        case .disconnected, .tooSlow, .unreadable, .noMemory: true
        case .missing, .damaged, .unsupported, .tooLarge, .showThumbnail: false
        }
    }
}
