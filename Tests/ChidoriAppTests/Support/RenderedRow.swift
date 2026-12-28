import AppKit
import Testing
@testable import ChidoriApp

/// The pixels of a row of the folder tree, two for each point, without what is behind it.
@MainActor
struct RenderedRow {
    private let bitmap: NSBitmapImageRep
    private let height: CGFloat

    init(_ row: OutlineRowCellView, in appearance: NSAppearance.Name = .aqua) throws {
        row.appearance = NSAppearance(named: appearance)
        row.layoutSubtreeIfNeeded()
        let size = row.bounds.size
        let empty = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap = try #require(empty.retagging(with: .sRGB))
        bitmap.size = size
        height = size.height
        row.cacheDisplay(in: row.bounds, to: bitmap)
    }

    /// The color at a point of the row, or nil where something behind it shines through.
    func color(at point: NSPoint) -> CellPicture.Pixel? {
        pixel(Int(point.x * 2), Int((height - point.y) * 2))
    }

    /// - Parameter opacity: The least that counts, from 0 to 255. The edge of a dot is paler.
    private func pixel(_ x: Int, _ y: Int, opacity: UInt8 = 255) -> CellPicture.Pixel? {
        guard let data = bitmap.bitmapData, (0..<bitmap.pixelsWide).contains(x), (0..<bitmap.pixelsHigh).contains(y)
        else { return nil }
        let start = data + y * bitmap.bytesPerRow + x * 4
        return start[3] >= opacity ? .init(red: start[0], green: start[1], blue: start[2]) : nil
    }

    /// Where the dot of a color label is, in points of the row, or nil without one. Nothing else in a
    /// row has a color.
    var dot: NSRect? {
        var found = NSRect.null
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (pixel(x, y, opacity: 32)?.saturation ?? 0) > 0.5 {
                found = found.union(NSRect(
                    x: Double(x) / 2, y: height - Double(y + 1) / 2, width: 0.5, height: 0.5))
            }
        }
        return found.isNull ? nil : found
    }
}
