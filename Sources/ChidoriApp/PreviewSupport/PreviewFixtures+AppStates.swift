#if DEBUG
import ChidoriDomain
import ChidoriServices

/// Models without a library, or with an error.
extension PreviewFixtures {
    @MainActor
    static func makeFailureModel() -> AppModel {
        let model = AppModel(
            openEnvironment: { throw AppStartupError.catalogReadFailed },
            scheduledRescansEnabled: false,
            thumbnailCacheSettingsStore: .ephemeral(),
            sortPreferenceStore: .ephemeral()
        )
        model.hasStarted = true
        model.phase = .failed(.catalogReadFailed)
        model.libraryState = .failed(.catalogReadFailed)
        model.browserError = .loadFailed
        return model
    }

    @MainActor
    static func makeNoRootModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: false)
            let model = AppModel(
                openEnvironment: { environment },
                scheduledRescansEnabled: false,
                thumbnailCacheSettingsStore: .ephemeral(),
                sortPreferenceStore: .ephemeral()
            )
            model.hasStarted = true
            model.environment = environment
            model.phase = .ready(environment)
            model.libraryState = .noRootFolder
            return model
        } catch {
            return makeFailureModel()
        }
    }

    /// The library of a Mac on which the thumbnail cache can't be used.
    @MainActor
    static func makeModelWithoutThumbnailCache() -> AppModel {
        let model = makeModel()
        if case .ready(var environment) = model.phase {
            environment.keepsThumbnails = false
            model.phase = .ready(environment)
        }
        return model
    }

    @MainActor
    static func makeStartupFailureModel() -> AppModel {
        let model = AppModel(
            openEnvironment: { throw AppStartupError.catalogOpenFailed },
            scheduledRescansEnabled: false,
            thumbnailCacheSettingsStore: .ephemeral(),
            sortPreferenceStore: .ephemeral()
        )
        model.hasStarted = true
        model.phase = .failed(.catalogOpenFailed)
        return model
    }

    @MainActor
    static func makeDamagedCatalogModel() -> AppModel {
        let model = makeStartupFailureModel()
        model.phase = .failed(.catalogDamaged)
        model.catalogBackupStatus = CatalogBackupStatus(
            folder: backupFolder, lastBackup: .now, isCatalogDamaged: true)
        return model
    }

    @MainActor
    static func makeMissingCatalogModel() -> AppModel {
        let model = makeStartupFailureModel()
        model.phase = .failed(.catalogMissing)
        model.catalogBackupStatus = CatalogBackupStatus(folder: backupFolder, lastBackup: .now)
        return model
    }

    @MainActor
    static func makeLibraryFailureModel() -> AppModel {
        do {
            let environment = try makeEnvironment(includePartialFolders: false)
            let model = AppModel(
                openEnvironment: { environment },
                scheduledRescansEnabled: false,
                thumbnailCacheSettingsStore: .ephemeral(),
                sortPreferenceStore: .ephemeral()
            )
            model.hasStarted = true
            model.environment = environment
            model.phase = .ready(environment)
            model.libraryState = .failed(.catalogReadFailed)
            return model
        } catch {
            return makeFailureModel()
        }
    }

    @MainActor
    static func makeErrorModel() -> AppModel {
        let model = makeModel()
        model.browserError = .loadFailed
        model.labelError = .failed
        return model
    }
}
#endif
