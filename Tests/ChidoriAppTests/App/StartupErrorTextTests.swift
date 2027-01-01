// Covers features/app/startup-shell.feature and features/catalog/catalog-backup.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

extension WindowTests {
    /// What to do stands at the end of these texts, so a text that is cut off lacks just that.
    @Test(arguments: [HostedApp.smallest, NSSize(width: 1_280, height: 600)], [true, false])
    func everyReasonForNotStartingIsThereToItsEnd(size: NSSize, hasBackup: Bool) async throws {
        // The longest one, which comes after Show Backups in Finder.
        let notShown = CatalogBackupText.notShown(
            NewestBackup(path: "/backup", folderProblem: .folderMissing),
            CatalogBackupStatus(folder: PreviewFixtures.backupFolder))
        // The library is read from a catalog that could be opened.
        let cases = AppStartupError.allCases.map { (error: $0, isLibrary: false) } + [(.catalogReadFailed, true)]
        for (error, isLibrary) in cases {
            for reason in error.offersRestoring ? [nil, notShown] : [nil] {
                let model = isLibrary ? PreviewFixtures.makeLibraryFailureModel() : PreviewFixtures.makeStartupFailureModel()
                if !isLibrary { model.phase = .failed(error) }
                model.catalogBackupStatus = CatalogBackupStatus(
                    folder: PreviewFixtures.backupFolder, lastBackup: hasBackup ? .now : nil,
                    isCatalogDamaged: error == .catalogDamaged)
                model.backupsNotShown = reason
                try await expectWholeTexts(
                    model, size: size, "\(error), library: \(isLibrary), not shown: \(reason != nil)")
            }
        }
    }

    private func expectWholeTexts(_ model: AppModel, size: NSSize, _ name: String) async throws {
        // A text that needs more than the smallest window has would make that larger.
        let controller = NSHostingController(rootView: AppShellView(model: model))
        #expect(controller.sizeThatFits(in: .zero) == HostedApp.smallest, "\(name)")
        let drawn = try await DrawnView(AppShellView(model: model), width: size.width, height: size.height, .aqua)
        defer { drawn.close() }
        let texts = drawn.texts()
        #expect(!texts.isEmpty, "\(name)")
        for (text, _, frame) in texts {
            // The heading is read together with the text below it, and a message begins with its
            // kind, which is only a symbol.
            let heading = ["Can't open chidori", "Can't load the library"].first(where: text.hasPrefix)
            var rest = heading.map { String(text.dropFirst($0.count)) } ?? text
            if rest.hasPrefix(". ") { rest.removeFirst(2) }
            let isMessage = rest.hasPrefix("Urgent: ")
            if isMessage { rest.removeFirst("Urgent: ".count) }
            // One point more, because the frame is rounded.
            let width = frame.width + 1
            let needed = (heading.map { height(of: $0, .title, width: width) } ?? 0)
                + (rest.isEmpty ? 0 : height(of: rest, isMessage ? .explanation : .text, width: width))
            #expect(frame.height >= needed - 1, "\(name): \(text)")
        }
    }

    /// How high a text is that has all the lines it needs.
    private func height(of text: String, _ role: TextRole, width: CGFloat) -> CGFloat {
        NSHostingController(rootView: Text(text).font(.role(role)).monospacedDigit())
            .sizeThatFits(in: NSSize(width: width, height: 10_000)).height
    }

    /// Nobody can add anything there, unlike in the open window.
    @Test(arguments: [true, false])
    func aCatalogDamagedAtTheStartSaysOnlyWhatToDo(hasBackup: Bool) throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let backup = hasBackup
            ? "Restore the newest backup to get your labels and keywords back. chidori made it on \(CatalogBackupText.dateText(date))."
            : "If you have a backup, restore it to get your labels and keywords back."
        let status = CatalogBackupStatus(
            folder: PreviewFixtures.backupFolder, lastBackup: hasBackup ? date : nil, isCatalogDamaged: true)
        for model in [PreviewFixtures.makeDamagedCatalogModel(), PreviewFixtures.makeLibraryFailureModel()] {
            model.catalogBackupStatus = status
            model.backupsNotShown = "No backup was found."
            let window = OffscreenWindow(AppShellView(model: model))
            defer { window.close() }
            #expect(window.spokenNames(.staticText).last
                == "Urgent: The catalog is damaged. \(backup) No backup was found.")
        }
    }
}
#endif
