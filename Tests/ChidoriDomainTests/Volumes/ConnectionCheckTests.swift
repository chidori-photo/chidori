// Covers the connection check in features/indexing/nas-outages.feature.
import Testing
import ChidoriDomain

private let mount = VolumeMount(path: "/Volumes/share", sessionID: 1)

private func file(_ path: String) throws -> RelativePath { try RelativePath("Library/" + path) }

private func folder(_ id: Int64, _ path: String) throws -> Folder {
    try Folder(id: id, volumeID: 1, parentID: 1, path: try file(path), indexState: .notIndexed)
}

/// A check whose volume still has its mount.
private func mounted(_ check: ConnectionCheck) -> ConnectionCheck {
    var check = check
    check.foundMount(mount)
    return check
}

@Test(arguments: [nil, VolumeMount(path: mount.path, sessionID: 2), VolumeMount(path: "/Volumes/share-1", sessionID: 1)])
func anotherMountIsADisconnectWithoutAnyRead(current: VolumeMount?) throws {
    var check = ConnectionCheck(mount: mount, knownFile: try file("a.jpg"))
    #expect(check.step == .findMount)
    check.foundMount(current)
    #expect(check.step == .ended(.disconnected))
}

@Test(arguments: [
    (UncachedReadResult.succeeded, ConnectionCheck.Verdict.answers(try! file("a.jpg"))),
    (.failed, .disconnected),
])
func oneReadDecides(result: UncachedReadResult, verdict: ConnectionCheck.Verdict) throws {
    var check = mounted(ConnectionCheck(mount: mount, knownFile: try file("a.jpg")))
    check.read(try file("a.jpg"), result)
    #expect(check.step == .ended(verdict))
}

@Test func aFileThatWasReadComesBeforeListedOnesAndThoseBeforeTheCatalog() throws {
    let listed = [try file("b.jpg"), try file("c.jpg")]
    #expect(mounted(ConnectionCheck(mount: mount, knownFile: try file("a.jpg"), listedFiles: listed)).step
        == .read(try file("a.jpg")))
    #expect(mounted(ConnectionCheck(mount: mount, listedFiles: listed)).step == .chooseFile(listed))
    #expect(mounted(ConnectionCheck(mount: mount)).step == .chooseFromCatalog(gone: nil))
}

/// It was there a moment ago, so it says more than a random one.
@Test func aListedFileComesNextIfTheOneThatWasReadIsGone() throws {
    let known = try file("a.jpg"), listed = [try file("b.jpg")]
    var check = mounted(ConnectionCheck(mount: mount, knownFile: known, listedFiles: listed))
    check.read(known, .gone)
    #expect(check.step == .chooseFile(listed))
    check.chose(listed[0])
    check.read(listed[0], .gone)
    #expect(check.step == .chooseFromCatalog(gone: listed[0]))
}

/// Then their folder was renamed after it was listed, and the others in it are gone too.
@Test func noListedFileComesNextIfTheOneThatWasReadIsAmongThem() throws {
    let known = try file("a.jpg")
    var check = mounted(ConnectionCheck(mount: mount, knownFile: known, listedFiles: [known, try file("b.jpg")]))
    check.read(known, .gone)
    #expect(check.step == .chooseFromCatalog(gone: known))
}

@Test func aFileThatIsGoneProvesNothingAndTheThirdOneEndsTheCheck() throws {
    var check = mounted(ConnectionCheck(mount: mount))
    for name in ["a.jpg", "b.jpg", "c.jpg"] {
        let file = try file(name)
        check.chose(file)
        #expect(check.step == .read(file))
        check.read(file, .gone)
        #expect(check.step == (name == "c.jpg" ? .ended(.disconnected) : .chooseFromCatalog(gone: file)))
    }
}

@Test func withoutAnyFileOnlyTheMountCounts() throws {
    var check = mounted(ConnectionCheck(mount: mount))
    check.chose(nil)
    #expect(check.step == .ended(.onlyMounted))
}

/// The newest backup, on a volume without the library.
@Test func onlyFileOfAVolumeDecidesUnlessItIsGone() throws {
    let backup = try file("backup")
    #expect(mounted(ConnectionCheck(mount: mount, onlyFile: nil)).step == .ended(.onlyMounted))
    for (result, verdict) in [
        (UncachedReadResult.succeeded, ConnectionCheck.Verdict.answers(backup)), (.failed, .disconnected),
        (.gone, .onlyMounted),
    ] {
        var check = mounted(ConnectionCheck(mount: mount, onlyFile: backup))
        #expect(check.step == .read(backup))
        check.read(backup, result)
        #expect(check.step == .ended(verdict))
    }
}

@Test func noOtherFileAfterOneThatIsGoneIsADisconnect() throws {
    var check = mounted(ConnectionCheck(mount: mount, knownFile: try file("a.jpg")))
    check.read(try file("a.jpg"), .gone)
    check.chose(nil)
    #expect(check.step == .ended(.disconnected))
}

/// The gone file and the folder in doubt can be in the same renamed folder.
@Test func theNextFileComesFromOutsideTheFolderThatBothAreIn() throws {
    let search = ConnectionCheck.Search(outside: [9], notDirectlyIn: 8)
    let check = ConnectionCheck(mount: mount, folderInDoubt: try folder(9, "Year/Trips/B"), search: search)
    let year = try folder(2, "Year"), trips = try folder(3, "Year/Trips")

    #expect(check.searches(afterGoneFileIn: [year, trips, try folder(4, "Year/Trips/A")])
        == [.init(outside: [9, 3], notDirectlyIn: 8), search])
    #expect(check.searches(afterGoneFileIn: [year, try folder(5, "Year/Trips 2")])
        == [.init(outside: [9, 2], notDirectlyIn: 8), search])
    #expect(check.searches(afterGoneFileIn: [try folder(6, "Other")]) == [search])
    #expect(check.searches(afterGoneFileIn: []) == [search])
}

/// Without a folder in doubt, nobody knows which folder above the gone file was renamed. The
/// outermost one contains it for sure, but there may be no file outside of it.
@Test func withoutAFolderInDoubtTheNextFileComesFromAsFarAwayAsPossible() throws {
    let search = ConnectionCheck.Search(notDirectlyIn: 8)
    let check = ConnectionCheck(mount: mount, search: search)

    #expect(check.searches(afterGoneFileIn: [try folder(2, "Year"), try folder(3, "Year/Trips")]) == [
        .init(outside: [2], notDirectlyIn: 8), .init(outside: [3], notDirectlyIn: 8), search,
    ])
    #expect(check.searches(afterGoneFileIn: []) == [search])
}
