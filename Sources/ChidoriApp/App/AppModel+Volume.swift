import ChidoriServices

/// Noticing that the library's volume is gone or back, without the user doing anything.
///
/// Whatever suggests a change only leads to a look: a report of macOS, or a connection
/// check that failed, or the answer to Connect. What is found goes through `loadLibrary`, so the
/// status, the messages and VoiceOver have one source.
extension AppModel {
    /// Looks whenever macOS reports a change, for as long as the model holds the observer.
    ///
    /// It also looks once now: while the NAS doesn't answer, the first refresh gives up and
    /// shows that the volume doesn't answer, and macOS reports nothing when the answer comes.
    func watchVolume() {
        volume.observer = environment?.volumeMonitor?.observe { [weak self] report in
            Task {
                switch report {
                case .volumesChanged:
                    if await self?.lookAtVolume() == .available {
                        await self?.noticeNewMount()
                    }
                case .woke: await self?.noteWake()
                }
            }
        }
        if volume.observer != nil {
            Task { [weak self] in await self?.lookAtVolume() }
        }
    }

    /// Lets macOS connect the share of the library's volume.
    func connectVolume() async {
        guard let mounter = environment?.volumeMounter,
              let identity = currentSnapshot?.volumeStatus?.identity else {
            return
        }
        await volume.connect(
            identity, with: mounter,
            isShown: { currentSnapshot?.volumeStatus?.identity == identity },
            look: { await lookAtVolume() })
    }

    /// Notices that the volume was mounted again since this last asked.
    ///
    /// It can be unmounted and mounted between two looks, which then both find it there. Only
    /// the mount itself tells that it is another one.
    func noticeNewMount() async {
        guard let mount = await environment?.indexer.currentMount() else {
            return
        }
        let before = volume.mount
        volume.mount = mount
        if let before, before != mount {
            noteVolumeIsBack()
        }
    }

    /// Looks whether the volume is there, and refreshes the library if that has changed.
    /// This can take as long as the NAS doesn't answer, so nothing should wait for it.
    /// - Returns: What it found, or nil if there is nothing to look for.
    @discardableResult
    func lookAtVolume() async -> VolumeAvailability? {
        // Without a library there is no volume to look for.
        guard let snapshots = environment?.getLibrarySnapshot,
              let found = try? await snapshots.lookAtVolumeAgain() else {
            return nil
        }
        volume.found = found
        await showFoundVolume()
        return found
    }

    /// Refreshes the library if it shows something else than `lookAtVolume` found.
    ///
    /// A refresh that is running may have looked before that. It isn't replaced, because at
    /// launch it restores the last session. `loadLibrary` calls this again at its end.
    func showFoundVolume() async {
        guard endedLoadGeneration == loadGeneration, let environment, let found = volume.found else {
            return
        }
        volume.found = nil
        if let shown = currentSnapshot?.volumeStatus?.availability, shown != found {
            await loadLibrary(using: environment)
        }
    }
}
