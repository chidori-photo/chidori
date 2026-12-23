import Foundation
import ChidoriDomain

/// Loads the photos that Loupe view shows, one at a time, with the next and the
/// previous one ahead.
///
/// The view calls it whenever another photo is shown or its size changes, with
/// the items as the catalog has them now:
///
///     // The view's size in pixels, which is points times `backingScaleFactor`.
///     guard let box = PixelSize(width: …, height: …) else { return }
///     let photo = try await photos.show(item, fitting: box, next: next, previous: previous)
///     layer.contents = photo.makeCGImage()
///
/// - Until the photo arrives, show its thumbnail. For `LargePhotoError`, keep the
///   thumbnail and say why.
/// - Ignore `CancellationError`. Only the newest call returns something: a new one
///   ends all earlier ones with that error, also if they already have a photo.
/// - For 100%, call `fullSize(of:)`. It counts as a new call too. `LargePhoto.fullSize`
///   already tells how large the photo will be.
/// - While the window is being resized, scale the photo you have and call `show`
///   once at the end, because another size means reading the file again.
/// - When the view closes, cancel the task that called and call `freeMemory()`.
///
/// Only one photo is read at a time, so that nothing slows down the one the user
/// waits for. Reads can block for a long time while the NAS is stalled, and
/// nothing can end them (decision 0016). The `reader` frees their place at once
/// when another photo is asked for, up to its limit of threads. It must not be
/// shared with indexing or anything else that could use up its places.
///
/// An `actor`, because calls overlap: while one waits for the NAS, the next one
/// must be able to replace it.
public actor LargePhotos {
    private(set) var callCount = 0
    var isLoading: Bool { false }
    var cachedBytes: Int { 0 }

    public init(
        store: any CatalogStore,
        connection: any VolumeConnection,
        loader: any LargePhotoLoader,
        reader: NASReader,
        decodingThreads: NASReader = NASReader(maxReads: 1, maxThreads: 2),
        memoryLimit: Int = 512 << 20,
        randomSeed: UInt64
    ) {}

    /// Not built yet: always fails.
    public func show(
        _ item: MediaItem,
        fitting box: PixelSize,
        next: MediaItem? = nil,
        previous: MediaItem? = nil
    ) async throws -> LargePhoto {
        callCount += 1
        throw LargePhotoError.tooLarge
    }

    /// Not built yet: always fails.
    public func fullSize(of item: MediaItem) async throws -> LargePhoto {
        throw LargePhotoError.tooLarge
    }

    public func freeMemory() {}
}
