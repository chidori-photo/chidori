#if DEBUG
import Foundation
import ChidoriDomain

/// Made-up answers about moving a folder.
extension PreviewFixtures {
    /// Works out an answer as the catalog does, for so many labeled photos of each kind.
    /// - Parameter isEmpty: Whether the folder has no photo at all. Otherwise it has at least one without a label.
    static func moveReadiness(
        safe: Int = 0, unread: Int = 0, unreadable: Int = 0, copiesInside: Int = 0, missingCopies: Int = 0,
        newCopies: Int = 0, possibleCopies: Int = 0, checked: Date = .now, elsewhere: Date = .now,
        hasFolderLabel: Bool = false, collections: [String] = [], isEverythingIndexed: Bool = true,
        hasUnindexedSubfolder: Bool = false, isSubfolderIndexing: Bool = false,
        areOthersReadable: Bool = true, isOtherIndexing: Bool = false, isEmpty: Bool = false
    ) -> MoveReadiness {
        func milliseconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }
        func folder(
            _ id: Int64, in parentID: Int64?, _ date: Date?, _ state: IndexState? = nil, hasLabel: Bool = false
        ) -> MoveReadinessCount.FolderFacts {
            .init(
                id: id, parentID: parentID, indexState: state ?? (date == nil ? .notIndexed : .indexed),
                lastCheckedAt: date.map(milliseconds), unchangedAt: nil, hasFailed: false, isMissing: false, isChosen: false,
                subfoldersKnown: true, hasOtherName: false, hasLabel: hasLabel)
        }
        let now = Date.now
        // The library, the folder that would be moved, and one beside it.
        var folders = [folder(1, in: nil, elsewhere, areOthersReadable ? nil : .stale),
                       folder(2, in: 1, checked, hasLabel: hasFolderLabel),
                       folder(3, in: 1, elsewhere, areOthersReadable ? nil : .stale)]
        if !isEverythingIndexed { folders.append(folder(4, in: 1, nil)) }
        if hasUnindexedSubfolder { folders.append(folder(5, in: 2, nil)) }
        if isSubfolderIndexing { folders.append(folder(6, in: 2, nil, .indexing)) }
        if isOtherIndexing { folders.append(folder(7, in: 1, nil, .indexing)) }
        var id: Int64 = 0
        var failures = ReadFailures(folderIDs: areOthersReadable ? [] : [1, 3])
        var photos: [MoveReadinessCount.Photo<Int64>] = []
        func add(
            to folderID: Int64 = 2, size: Int64, isRead: Bool = true, isMissing: Bool = false, isNew: Bool = false,
            isLabeled: Bool = false
        ) {
            id += 1
            photos.append(.init(
                id: id, folderID: folderID, fileSize: size, modifiedAt: id * 1_000, fingerprint: isRead ? size : nil,
                isMissing: isMissing, isProvisional: isNew, isAnnotated: isLabeled))
        }
        var size: Int64 = 0
        func each(_ count: Int, isRead: Bool = true, other: () -> Void = {}) {
            for _ in 0..<count {
                size += 1
                other()
                add(size: size, isRead: isRead, isLabeled: true)
            }
        }
        each(safe)
        each(unread, isRead: false)
        each(unreadable, isRead: false) { failures.photos[id + 1] = .permissionDenied }
        each(possibleCopies) { add(to: 3, size: size, isRead: false) }
        each(copiesInside) { add(size: size) }
        each(missingCopies) { add(to: 3, size: size, isMissing: true) }
        each(newCopies) { add(to: 3, size: size, isNew: true) }
        var count = MoveReadinessCount(
            of: 2, among: folders, waiting: [], at: milliseconds(now), failures: failures)
        if !isEmpty { count.addFoldersWithContent([2]) }
        for (index, text) in collections.enumerated() {
            guard let name = try? CollectionName(text),
                  let rules = try? RuleTree(.folder(2, includesSubfolders: true)) else { continue }
            count.add(SmartCollection(id: Int64(index + 1), name: name, rules: rules), movingFolderAt: "/italy")
        }
        var group = MoveReadinessCount.SameSize<Int64>()
        for photo in photos { count.add(photo, to: &group) }
        count.end(&group)
        return count.result
    }

    /// Every kind of answer.
    static var moveMoments: [(name: String, moment: MoveMoment)] {
        let anHourAgo = Date.now.addingTimeInterval(-3_600)
        let threeDaysAgo = Date.now.addingTimeInterval(-3 * 86_400)
        let unread = moveReadiness(safe: 290, unread: 140)
        return [
            ("safe", MoveMoment(readiness: moveReadiness(safe: 212, checked: anHourAgo))),
            ("safe-with-folder-label", MoveMoment(readiness: moveReadiness(
                safe: 212, checked: anHourAgo, hasFolderLabel: true, isEverythingIndexed: false))),
            ("safe-with-collection", MoveMoment(readiness: moveReadiness(
                safe: 212, checked: anHourAgo, collections: ["Best of Italy"]))),
            ("safe-with-collections", MoveMoment(readiness: moveReadiness(
                safe: 212, checked: anHourAgo, hasFolderLabel: true,
                collections: ["Best of Italy", "Italy without keywords", "To print", "Trips", "Unrated"]))),
            ("only-folder-label", MoveMoment(readiness: moveReadiness(hasFolderLabel: true))),
            ("only-label-of-empty-folder", MoveMoment(readiness: moveReadiness(hasFolderLabel: true, isEmpty: true))),
            ("unread", MoveMoment(readiness: unread)),
            ("reading", MoveMoment(readiness: moveReadiness(safe: 389, unread: 41), turn: .running)),
            ("comes-next", MoveMoment(readiness: unread, turn: .next)),
            ("possible-copies", MoveMoment(readiness: moveReadiness(safe: 400, newCopies: 2, possibleCopies: 28))),
            ("not-checked", MoveMoment(readiness: moveReadiness(
                safe: 212, checked: threeDaysAgo, elsewhere: threeDaysAgo))),
            ("others-unreadable", MoveMoment(readiness: moveReadiness(
                safe: 212, checked: anHourAgo, elsewhere: threeDaysAgo, areOthersReadable: false))),
            ("indexing", MoveMoment(readiness: moveReadiness(
                safe: 212, checked: anHourAgo, isSubfolderIndexing: true, isOtherIndexing: true))),
            ("copies", MoveMoment(readiness: moveReadiness(safe: 206, copiesInside: 4, missingCopies: 2))),
            ("cannot-be-read", MoveMoment(readiness: moveReadiness(safe: 209, unreadable: 3))),
            ("everything", MoveMoment(readiness: moveReadiness(
                safe: 380, unread: 20, unreadable: 3, newCopies: 2, possibleCopies: 28,
                checked: threeDaysAgo, elsewhere: threeDaysAgo, hasUnindexedSubfolder: true))),
            ("finding-out", MoveMoment(isSlow: true)),
            ("no-answer", MoveMoment(hasFailed: true)),
        ]
    }
}
#endif
