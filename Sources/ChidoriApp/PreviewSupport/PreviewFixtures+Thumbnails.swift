#if DEBUG
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import ChidoriDomain

/// Synthetic thumbnails, and the grid that shows them.
extension PreviewFixtures {
    // MARK: - Thumbnails and composite previews

    static func thumbnailStates(for items: [MediaItem]) -> [Int64: ThumbnailState] {
        var states: [Int64: ThumbnailState] = [:]
        for item in items where !item.isMissing && item.kind != .unsupported {
            states[item.id] = loadedThumbnail(of: item)
        }
        return states
    }

    static func mixedThumbnailStates(for items: [MediaItem]) -> [Int64: ThumbnailState] {
        var states: [Int64: ThumbnailState] = [:]
        var index = 0
        for item in items where item.kind != .unsupported {
            guard !item.isMissing else {
                // As if it was seen before.
                states[item.id] = loadedThumbnail(of: item)
                continue
            }
            switch index % 3 {
            case 0:
                states[item.id] = loadedThumbnail(of: item)
            case 1:
                states[item.id] = .loading
            default:
                states[item.id] = .unavailable
            }
            index += 1
        }
        return states
    }

    @MainActor
    static func thumbnailGridPreview(
        layout: ThumbnailGridViewLayout,
        thumbnailSize: Double = 160,
        mixedStates: Bool = false
    ) -> AnyView {
        do {
            let environment = try makeEnvironment(includePartialFolders: true)
            let model = try makeModel(using: environment, selection: .photos)
            guard let contents = model.folderContents else {
                throw PreviewFixtureError.missingFolder("Photos")
            }
            if mixedStates {
                let items = contents.snapshot.itemIDs.compactMap { contents.loadedItems[$0] }
                for (itemID, state) in mixedThumbnailStates(for: items) {
                    model.thumbnails[itemID] = state
                }
            }
            let label: String
            let height: CGFloat
            switch layout {
            case .grid:
                label = "Items in Photos"
                height = 460
            case .filmstrip:
                label = "Filmstrip"
                height = ThumbnailGridMetrics.filmstripHeight(
                    side: ThumbnailGridMetrics.clampedFilmstripSide(thumbnailSize),
                    scrollerStyle: NSScroller.preferredScrollerStyle
                )
            }
            return AnyView(
                ThumbnailGridView(
                    model: model,
                    source: contents.source,
                    snapshot: contents.snapshot,
                    snapshotRevision: 1,
                    loadedItems: contents.loadedItems,
                    accessibilityLabel: label,
                    selection: model.selection,
                    layout: layout,
                    thumbnailSize: thumbnailSize
                )
                .frame(width: 760, height: height)
            )
        } catch {
            return AnyView(PreviewFixtureErrorView(message: "Preview fixtures failed: \(error)"))
        }
    }

    /// In the shape of the photo. A video has the usual one.
    private static func loadedThumbnail(of item: MediaItem) -> ThumbnailState {
        guard case .photo(let metadata) = item.metadata, let width = metadata.width, let height = metadata.height,
              width > 0, height > 0 else { return loadedThumbnail(seed: item.id) }
        let longest = max(width, height)
        return loadedThumbnail(seed: item.id, width: 320 * width / longest, height: 320 * height / longest)
    }

    static func loadedThumbnail(seed: Int64, width: Int = 320, height: Int = 240) -> ThumbnailState {
        let photo = try? thumbnailDecoder.decodeThumbnail(thumbnailData(seed: seed, width: width, height: height))
        return photo.flatMap(DecodedThumbnail.init).map(ThumbnailState.loaded) ?? .unavailable
    }

    static func thumbnailData(seed: Int64, width: Int = 320, height: Int = 240) -> Data {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return Data()
        }
        let hue = CGFloat((seed * 67) % 360) / 360
        let top = NSColor(calibratedHue: hue, saturation: 0.45, brightness: 0.85, alpha: 1).cgColor
        let bottom = NSColor(
            calibratedHue: (hue + 0.12).truncatingRemainder(dividingBy: 1),
            saturation: 0.65,
            brightness: 0.55,
            alpha: 1
        ).cgColor
        if let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [top, bottom] as CFArray,
            locations: [0, 1]
        ) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: CGFloat(width), y: 0),
                options: []
            )
        }
        for step in 0..<8 {
            let fraction = CGFloat((step * 31 + Int(seed) * 17) % 100) / 100
            context.setFillColor(
                NSColor(
                    calibratedHue: (hue + fraction * 0.5).truncatingRemainder(dividingBy: 1),
                    saturation: 0.4,
                    brightness: 0.95,
                    alpha: 0.25
                ).cgColor
            )
            let size = CGFloat(40 + ((step * 29 + Int(seed) * 7) % 80))
            let x = CGFloat((step * 41 + Int(seed) * 13) % width)
            let y = CGFloat((step * 37 + Int(seed) * 11) % height)
            context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
        }
        guard let image = context.makeImage() else {
            return Data()
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return Data()
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else {
            return Data()
        }
        return data as Data
    }
}
#endif
