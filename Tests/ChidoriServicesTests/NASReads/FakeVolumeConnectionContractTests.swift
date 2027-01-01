// Covers the connection check in features/indexing/nas-outages.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport

@Test func fakeVolumeConnectionSatisfiesTheContract() throws {
    let directory = URL(fileURLWithPath: "/fake", isDirectory: true)
    func configured(mountPath: String?) -> FakeVolumeConnection {
        let connection = FakeVolumeConnection(mountResolver: FakeMountResolver(path: mountPath))
        connection.setResult(.gone)
        connection.setResult(.succeeded, atPath: "/fake/photo.jpg")
        connection.setResult(.failed, atPath: "/fake/locked.jpg")
        return connection
    }
    try assertVolumeConnectionContract(
        mounted: configured(mountPath: "/"),
        unmounted: configured(mountPath: nil),
        directory: directory
    )
}
