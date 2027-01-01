import ChidoriServices

/// Noticing that the library's volume is gone or back, without the user doing anything.
///
/// Whatever suggests a change only leads to a look: a report of macOS, or a connection
/// check that failed. The answer goes through `loadLibrary`, as with Check Volume Again, so
/// the status, the messages and VoiceOver have one source.
extension AppModel {
    /// Looks whenever macOS reports a change, for as long as the model holds the observer.
    ///
    /// It also looks once now: while the NAS doesn't answer, the first refresh gives up and
    /// shows the volume as unavailable, and macOS reports nothing when the answer comes.
    func watchVolume() {
        volumeObserver = environment?.volumeMonitor?.observe { [weak self] in
            Task { await self?.lookAtVolume() }
        }
        if volumeObserver != nil {
            Task { [weak self] in await self?.lookAtVolume() }
        }
    }

    /// Lets macOS connect the share of the library's volume.
    func connectVolume() async {}

    /// Looks whether the volume is there, and refreshes the library if that has changed.
    /// This can take as long as the NAS doesn't answer, so nothing should wait for it.
    func lookAtVolume() async {
        // Without a library there is no volume to look for.
        guard let snapshots = environment?.getLibrarySnapshot,
              let found = try? await snapshots.lookAtVolumeAgain() else {
            return
        }
        foundVolume = found
        await showFoundVolume()
    }

    /// Refreshes the library if it shows something else than `lookAtVolume` found.
    ///
    /// A refresh that is running may have looked before that. It isn't replaced, because at
    /// launch it restores the last session. `loadLibrary` calls this again at its end.
    func showFoundVolume() async {
        guard endedLoadGeneration == loadGeneration, let environment, let found = foundVolume else {
            return
        }
        foundVolume = nil
        if let shown = currentSnapshot?.volumeStatus?.availability, shown != found {
            await loadLibrary(using: environment)
        }
    }
}
