import CoreGraphics
import Foundation
import ChidoriServices

extension LargePhoto {
    /// Makes an image that a layer or view can draw. It uses the photo's own pixels
    /// without copying them, so this is quick enough for the main thread.
    func makeCGImage() -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3),
              let provider = CGDataProvider(data: pixels as CFData) else {
            return nil
        }
        return CGImage(
            width: size.width,
            height: size.height,
            bitsPerComponent: 8,
            bitsPerPixel: 8 * Self.bytesPerPixel,
            bytesPerRow: size.width * Self.bytesPerPixel,
            space: colorSpace,
            // Blue, green, red and alpha, as `pixels` describes.
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
