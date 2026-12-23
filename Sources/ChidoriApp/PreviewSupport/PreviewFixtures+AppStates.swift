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
