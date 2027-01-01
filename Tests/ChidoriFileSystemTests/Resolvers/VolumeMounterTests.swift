// Covers the connecting in features/indexing/volume-status.feature.
import Darwin
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriFileSystem

private func share(_ server: String = "server", _ name: String = "share") throws -> VolumeIdentity {
    try #require(VolumeIdentity(networkServer: server, share: name))
}

/// What the adapter asked macOS to do. It answers with `status`, or never.
private final class AskedMacOS: Sendable {
    private struct State {
        var urls: [URL] = []
        var cancels = 0
    }

    private let state = Mutex(State())
    var urls: [URL] { state.withLock { $0.urls } }
    var cancels: Int { state.withLock { $0.cancels } }

    func mounter(
        answering status: Int32? = nil, refusing: Int32? = nil, timeLimit: Duration = .seconds(300)
    ) -> SystemVolumeMounter {
        SystemVolumeMounter(start: { url, report in
            self.state.withLock { $0.urls.append(url) }
            if let refusing { return .refused(refusing) }
            if let status { report(status) }
            return .started(cancel: { self.state.withLock { $0.cancels += 1 } })
        }, timeLimit: timeLimit)
    }
}

@Test(arguments: [
    ("server", "share"), ("nas.local", "my photos"), ("Büro Server._smb._tcp.local", "Fötos"),
    ("server", "100% raw%20"), ("server", "a#b?c&d"), ("fe80::1", "share"), ("192.0.2.1", "share$"),
])
func theAddressOfAShareIsReadBackAsTheSameVolume(server: String, name: String) throws {
    let volume = try share(server, name)
    let url = try #require(SystemVolumeMounter.url(for: volume))
    #expect(url.scheme == "smb")
    #expect(url.user == nil)
    #expect(url.password == nil)
    // As `SystemVolumeMountResolver` reads the address of a mounted share.
    #expect(SystemVolumeMountResolver.networkIdentity(fromRemountURL: url) == volume)
}

@Test func theAddressHasServerAndShareInTheirStoredSpelling() throws {
    let url = try #require(SystemVolumeMounter.url(for: try share("NAS.Local", "My Fötos 100%")))
    #expect(url.absoluteString == "smb://nas.local/my%20f%C3%B6tos%20100%25")
}

@Test func aLocalVolumeHasNoAddress() throws {
    let local = try #require(VolumeIdentity(localUUID: "0f8fad5b-d9cb-469f-a165-70867728950e"))
    #expect(SystemVolumeMounter.url(for: local) == nil)
}

@Test(arguments: [
    (Int32(0), VolumeMountOutcome.mounted), (EEXIST, .mounted), (ECANCELED, .canceled), (-128, .canceled),
    (ETIMEDOUT, .failed(.noAnswer)), (EHOSTDOWN, .failed(.noAnswer)),
    (EHOSTUNREACH, .failed(.serverNotReached)), (ENETUNREACH, .failed(.serverNotReached)),
    (ENETDOWN, .failed(.serverNotReached)), (ECONNREFUSED, .failed(.serverNotReached)),
    (EAUTH, .failed(.notAllowed)), (EACCES, .failed(.notAllowed)), (EPERM, .failed(.notAllowed)),
    (ENOENT, .failed(.shareNotFound)), (-6600, .failed(.other(-6600))),
])
func whatMacOSAnswers(status: Int32, outcome: VolumeMountOutcome) async throws {
    let macOS = AskedMacOS()
    #expect(await macOS.mounter(answering: status).mount(try share()) == outcome)
    #expect(await macOS.mounter(refusing: status == 0 ? EINVAL : status).mount(try share())
        == (status == 0 ? .failed(.other(EINVAL)) : outcome))
    #expect(macOS.urls.map(\.absoluteString) == ["smb://server/share", "smb://server/share"])
}

@Test(.timeLimit(.minutes(1))) func aServerThatNeverAnswersIsGivenUp() async throws {
    let macOS = AskedMacOS()
    #expect(await macOS.mounter(timeLimit: .milliseconds(10)).mount(try share()) == .failed(.noAnswer))
    #expect(macOS.cancels == 1)
}

@Test(.timeLimit(.minutes(1))) func cancelingTheTaskCancelsTheRequest() async throws {
    let macOS = AskedMacOS()
    let volume = try share()
    let mounter = macOS.mounter()
    let request = Task { await mounter.mount(volume) }
    try await waitUntil { !macOS.urls.isEmpty }
    request.cancel()
    #expect(await request.value == .canceled)
    #expect(macOS.cancels == 1)
}

@Test(.timeLimit(.minutes(1))) func theSystemsMounterKeepsTheContract() async throws {
    // `.invalid` never resolves, and 192.0.2.1 is an address for documentation that no server
    // has. Neither shows a dialog.
    try await assertVolumeMounterContract(
        unreachable: SystemVolumeMounter.withoutDialogs(),
        silent: ToDocumentationAddress(mounter: SystemVolumeMounter.withoutDialogs()))
}

@Test(.timeLimit(.minutes(1))) func theFakeMounterKeepsTheContract() async throws {
    try await assertVolumeMounterContract(
        unreachable: FakeVolumeMounter(answer: .failed(.serverNotReached)), silent: FakeVolumeMounter())
}

@Test(.disabled("needs a real server: only the NAS shows what a mounted and an already mounted share answer"))
func aMountedShareIsReportedAsMounted() {}

/// Asks for the share at 192.0.2.1 whatever volume it is given.
private struct ToDocumentationAddress: VolumeMounter {
    let mounter: SystemVolumeMounter

    func mount(_ volume: VolumeIdentity) async -> VolumeMountOutcome {
        guard let silent = VolumeIdentity(networkServer: "192.0.2.1", share: "share") else {
            return .mounted
        }
        return await mounter.mount(silent)
    }
}
