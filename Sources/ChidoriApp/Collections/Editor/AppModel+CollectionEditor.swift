import Foundation
import ChidoriDomain
import ChidoriServices

/// Making and editing smart collections (decision 0023, "The editor").
extension AppModel {
    func newSmartCollection() async {}

    func editRules(of collection: CollectionReference) async {}

    func replaceRules(of collection: CollectionReference) async {}

    func cancelEditing(_ editor: CollectionEditor) {}

    func closeEditor(_ editor: CollectionEditor) {}

    func saveEditedCollection() {}
}
