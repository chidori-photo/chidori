import Testing
import ChidoriDomain
import ChidoriServices

/// What every `VolumeMounter` answers without a server. What a mounted and an already
/// mounted share answer can only be tried on a real one.
///
/// - Parameter unreachable: One whose server for these volumes can't be found.
/// - Parameter silent: One whose server for these volumes never answers.
public func assertVolumeMounterContract(
    unreachable: any VolumeMounter, silent: any VolumeMounter
) async throws {
    let share = try #require(VolumeIdentity(networkServer: "chidori-test.invalid", share: "share"))
    let local = try #require(VolumeIdentity(localUUID: "0f8fad5b-d9cb-469f-a165-70867728950e"))
    guard case .failed = await unreachable.mount(share) else {
        Issue.record("a server that can't be found connected")
        return
    }
    guard case .failed = await unreachable.mount(local) else {
        Issue.record("a local volume was connected")
        return
    }
    let request = Task { await silent.mount(share) }
    request.cancel()
    #expect(await request.value == .canceled)
}
