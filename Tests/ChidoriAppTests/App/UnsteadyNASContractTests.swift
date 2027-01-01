// Covers the connection check in features/indexing/nas-outages.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@Test func unsteadyNASSatisfiesTheVolumeConnectionContract() throws {
    let directory = URL(fileURLWithPath: "/fake", isDirectory: true)
    let mounted = UnsteadyNAS()
    mounted.setResult(.gone)
    mounted.setResult(.succeeded, atPath: "/fake/photo.jpg")
    mounted.setResult(.failed, atPath: "/fake/locked.jpg")
    let unmounted = UnsteadyNAS()
    unmounted.setMounted(false)
    try assertVolumeConnectionContract(
        mounted: mounted, unmounted: unmounted, directory: directory, mountedAt: "/Volumes/Test"
    )
}
