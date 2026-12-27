import ChidoriDomain
import ChidoriPersistence

/// Gives the folders of chidori the labels that LightCraft has for them, as `Gifts` does for photos:
/// nothing that chidori has is replaced, and what an earlier run has decided stays as it is.
///
/// - Parameter before: The folders in chidori that earlier runs have decided about.
/// - Returns: One for each folder of LightCraft that has a label.
func giveFolderLabels(
    _ labeled: [LightCraftFolder], _ places: PhotoPlaces, to catalog: CatalogDatabase, before: Set<Int64>
) throws -> [TakeoverReport.FolderLabel] {
    let found = labeled.map { folder in (folder: folder, place: places.folder(at: folder.path).folder) }
    // LightCraft can have one folder several times, such as by two mount points.
    var labels: [Int64: Set<Label>] = [:]
    for case (let folder, .known(let id, _)) in found { labels[id, default: []].insert(folder.label) }
    var results: [Int64: (result: TakeoverReport.FolderLabel.Result, path: String?)] = [:]
    for (id, wanted) in labels {
        guard let own = try catalog.folder(id: id) else { continue }
        let result: TakeoverReport.FolderLabel.Result
        if before.contains(id) {
            result = .takenBefore
        } else if wanted.count > 1 {
            result = .severalLabels
        } else if let label = own.colorLabel {
            result = wanted.contains(label) ? .alreadyThere : .otherLabel(label)
        } else {
            _ = try catalog.setFolderColorLabel(folderID: id, label: wanted.first)
            result = .given
        }
        results[id] = (result, own.path.displayPath)
    }
    return found.map { folder, place in
        let id: Int64? = if case .known(let id, _) = place { id } else { nil }
        let result = id.flatMap { results[$0] }
        return .init(
            path: folder.path, label: folder.label, id: id, chidoriPath: result?.path,
            result: result?.result ?? (place.isOutside ? .outsideRoot : place.hasSecondName ? .secondName : .unknownFolder))
    }
}

extension TakeoverReport.FolderLabel.Result {
    /// A folder that chidori doesn't know yet waits for a later run.
    var isDecided: Bool {
        switch self {
        case .given, .alreadyThere, .otherLabel, .severalLabels, .takenBefore: true
        case .unknownFolder, .secondName, .outsideRoot: false
        }
    }
}

private extension PhotoPlaces.Folder {
    var isOutside: Bool {
        switch self {
        case .outsideRoot, .otherVolume, .unusable: true
        case .known, .unknown, .secondSpelling: false
        }
    }

    var hasSecondName: Bool { if case .secondSpelling = self { true } else { false } }
}
