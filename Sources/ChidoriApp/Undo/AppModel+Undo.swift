import AppKit
import ChidoriDomain
import ChidoriServices

// Undo and redo in the window, which do nothing yet.

enum UndoDirection {
    case undo, redo
}

struct UndoMenu: Equatable {
    let undo: String?
    let redo: String?
}

struct UndoReport: Equatable {
    let text: String
    let isShown: Bool
    let isProblem: Bool
}

enum UndoText {
    static func name(_ action: UndoHistory.Action) -> String { "" }
}

extension AppModel {
    var undoMenu: UndoMenu { UndoMenu(undo: nil, redo: nil) }
    var undoReport: UndoReport? { nil }
    var undoReportSequence: Int { 0 }
    var runningChangeCount: Int { 0 }
    var newestChange: Task<Void, Never>? { nil }

    @discardableResult
    func takeBack(_ direction: UndoDirection) -> Task<Void, Never> { Task {} }

    @discardableResult
    func afterEarlierChanges(_ change: @escaping @MainActor (AppModel) async -> Void) -> Task<Void, Never> {
        Task { await change(self) }
    }

    func changePhotos<Result: Sendable>(
        using environment: AppEnvironment,
        _ change: @Sendable (isolated UndoableChanges) throws -> Result
    ) async throws -> Result {
        throw CatalogError.storageFailure
    }
}

final class PhotoUndoView: NSView {
    func perform(_ direction: UndoDirection, event: NSEvent?) {}
}
