// Covers the port behind features/browsing/large-photos.feature: the fake and the
// real adapter must behave the same.
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChidoriImaging
import ChidoriServices

private struct NoFixture: Error {}

/// The same files for a loader: a photo, an empty file, one that isn't a photo, and
/// a path without a file.
private struct LoaderFixture {
    let loader: any LargePhotoLoader
    let photo: String
    let empty: String
    let text: String
    let missing: String
    let photoContent: Data
    /// The size and time of the photo's file.
    let photoFile: PictureSource.SeenFile
}

private func box(_ width: Int, _ height: Int) throws -> LargePhotoSize {
    .fit(try #require(PixelSize(width: width, height: height)))
}

/// Runs the contract for a loader whose photo has 400 x 200 pixels.
private func checkContract(_ fixture: LoaderFixture) throws {
    let loader = fixture.loader
    func read(_ path: String) throws -> Data {
        try loader.readFile(atPath: path) { false }.data
    }

    let file = try read(fixture.photo)
    #expect(file == fixture.photoContent)
    #expect(try loader.readFile(atPath: fixture.photo) { false }.file == fixture.photoFile)
    #expect(try read(fixture.empty).isEmpty)
    #expect(throws: LargePhotoError.missing) { try read(fixture.missing) }
    #expect(throws: CancellationError.self) {
        try loader.readFile(atPath: fixture.photo) { true }
    }

    let full = PixelSize(width: 400, height: 200)
    for (size, expected) in [
        (.full, full),
        (try box(100, 100), PixelSize(width: 100, height: 50)),
        (try box(300, 50), PixelSize(width: 100, height: 50)),
        (try box(400, 200), full),
        (try box(5_000, 5_000), full),
    ] as [(LargePhotoSize, PixelSize?)] {
        let photo = try loader.decode(file, at: size)
        #expect(photo.size == expected)
        #expect(photo.fullSize == full)
        #expect(photo.isFullSize == (expected == full))
        #expect(photo.pixels.count == photo.size.width * photo.size.height * 4)
    }

    #expect(throws: LargePhotoError.damaged) { try loader.decode(Data(), at: .full) }
    let text = try read(fixture.text)
    #expect(text == Data("not a photo".utf8))
    #expect(throws: LargePhotoError.unsupported) { try loader.decode(text, at: .full) }
}

@Test func fakeLargePhotoLoaderSatisfiesTheContract() throws {
    let loader = FakeLargePhotoLoader()
    loader.setFile("/photo.jpg", "400 200")
    let photoFile = PictureSource.SeenFile(size: 7, modifiedAt: 1_000)
    loader.setSeenFile(photoFile, of: "/photo.jpg")
    loader.setFile("/empty.jpg", "")
    loader.setFile("/text.jpg", "not a photo")
    try checkContract(LoaderFixture(
        loader: loader,
        photo: "/photo.jpg",
        empty: "/empty.jpg",
        text: "/text.jpg",
        missing: "/missing.jpg",
        photoContent: Data("400 200".utf8),
        photoFile: photoFile
    ))
}

@Test func imageIOLargePhotoLoaderSatisfiesTheContract() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-large-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let photo = try jpeg(width: 400, height: 200)
    for (name, content) in [
        ("photo.jpg", photo), ("empty.jpg", Data()), ("text.jpg", Data("not a photo".utf8)),
    ] {
        try content.write(to: directory.appendingPathComponent(name))
    }
    func path(_ name: String) -> String { directory.appendingPathComponent(name).path }
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: path("photo.jpg"))
    try checkContract(LoaderFixture(
        loader: ImageIOLargePhotoLoader(),
        photo: path("photo.jpg"),
        empty: path("empty.jpg"),
        text: path("text.jpg"),
        missing: path("missing.jpg"),
        photoContent: photo,
        photoFile: PictureSource.SeenFile(size: Int64(photo.count), modifiedAt: 1_700_000_000_000)
    ))
}

private func jpeg(width: Int, height: Int) throws -> Data {
    let data = NSMutableData()
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ),
        let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else {
        throw NoFixture()
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NoFixture()
    }
    return data as Data
}
