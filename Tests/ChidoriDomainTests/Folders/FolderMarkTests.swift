// Covers the marks in features/browsing/folder-tree.feature.
import Testing
import ChidoriDomain

/// A small tree. Folders are named by their path below the root folder.
private struct Tree {
    private(set) var folders: [Folder] = []

    /// Adds a folder. The one above it must have been added before.
    mutating func add(
        _ path: String,
        _ state: IndexState,
        checked: Bool = false,
        failure: FolderFailure? = nil,
        isMissing: Bool = false,
        isChosen: Bool = false
    ) throws {
        let path = try RelativePath(path)
        let parent = folders.first { path.isDirectChild(of: $0.path) }
        folders.append(try Folder(
            id: Int64(folders.count + 1),
            volumeID: 1,
            parentID: parent?.id,
            path: path,
            indexState: state,
            lastCheckedAt: checked || state == .indexed ? 5 : nil,
            failure: failure,
            isMissing: isMissing,
            isChosen: isChosen
        ))
    }

    var marks: [String: FolderMark] {
        let marks = FolderTreeMarks(parentFirst: folders)
        return Dictionary(uniqueKeysWithValues: folders.map { ($0.path.displayPath, marks.mark(for: $0)) })
    }
}

@Test func markCoversEverythingInside() throws {
    var tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/New", .notIndexed)
    try tree.add("L/New/Sub", .notIndexed)
    try tree.add("L/Done", .indexed)
    try tree.add("L/Done/Sub", .indexed)
    try tree.add("L/Top", .indexed)
    try tree.add("L/Top/Sub", .indexed)
    try tree.add("L/Top/Sub/Deep", .notIndexed)
    try tree.add("L/Bottom", .notIndexed)
    try tree.add("L/Bottom/Sub", .notIndexed)
    try tree.add("L/Bottom/Sub/Deep", .indexed)
    #expect(tree.marks == [
        "L": .partlyIndexed,
        "L/New": .notIndexed, "L/New/Sub": .notIndexed,
        "L/Done": .indexed, "L/Done/Sub": .indexed,
        "L/Top": .partlyIndexed, "L/Top/Sub": .partlyIndexed, "L/Top/Sub/Deep": .notIndexed,
        "L/Bottom": .partlyIndexed, "L/Bottom/Sub": .partlyIndexed, "L/Bottom/Sub/Deep": .indexed,
    ])

}

/// All folders of a job are `indexing` in the catalog from its start.
@Test func folderOfAJobWaitsUntilItIsRead() throws {
    var tree = Tree()
    try tree.add("L", .indexing)
    try tree.add("L/New", .indexing)
    try tree.add("L/New/Sub", .indexing)
    try tree.add("L/Half", .indexed)
    try tree.add("L/Half/Sub", .indexing)
    try tree.add("L/Again", .indexing, checked: true)
    try tree.add("L/Again/Sub", .indexed)
    try tree.add("L/Again and new", .indexing, checked: true)
    try tree.add("L/Again and new/Sub", .indexing)
    #expect(tree.marks == [
        "L": .waiting(.some),
        "L/New": .waiting(.nothing), "L/New/Sub": .waiting(.nothing),
        "L/Half": .waiting(.some), "L/Half/Sub": .waiting(.nothing),
        "L/Again": .waiting(.everything), "L/Again/Sub": .indexed,
        "L/Again and new": .waiting(.some), "L/Again and new/Sub": .waiting(.nothing),
    ])
    let marks = FolderTreeMarks(parentFirst: tree.folders)
    #expect(tree.folders.allSatisfy { marks.mark(for: $0, isBeingRead: true) == .indexing })
}

/// It won't be done after the job, so it doesn't promise that.
@Test func folderWaitsOnlyIfTheJobReadsAllThatIsLeft() throws {
    var tree = Tree()
    try tree.add("L", .notIndexed)
    try tree.add("L/A", .notIndexed)
    try tree.add("L/A/Now", .indexing)
    try tree.add("L/B", .indexed)
    try tree.add("L/B/Now", .indexing)
    try tree.add("L/B/Later", .notIndexed)
    #expect(tree.marks == [
        "L": .partlyIndexed, "L/A": .notIndexed, "L/A/Now": .waiting(.nothing),
        "L/B": .partlyIndexed, "L/B/Now": .waiting(.nothing), "L/B/Later": .notIndexed,
    ])
}

/// Each problem folder first had the same state without the problem.
@Test func problemOfOneFolderKeepsTheMarksAboveIt() throws {
    typealias Problem = (state: IndexState, checked: Bool, failure: FolderFailure?, reason: FolderMark.Reason)
    let problems: [(before: IndexState, after: Problem)] = [
        (.indexed, (.stale, true, nil, .mayHaveChanged)),
        (.indexed, (.stale, true, .permissionDenied, .unreadable)),
        (.notIndexed, (.notIndexed, false, .timedOut, .unreadable)),
    ]
    for (before, after) in problems {
        for others in [IndexState.indexed, .notIndexed] {
            var tree = Tree()
            try tree.add("L", others)
            try tree.add("L/A", others)
            var broken = tree
            try tree.add("L/A/Bad", before)
            try broken.add("L/A/Bad", after.state, checked: after.checked, failure: after.failure)
            #expect(broken.marks["L/A/Bad"] == .needsALook(after.reason))
            #expect(broken.marks["L/A"] == tree.marks["L/A"])
            #expect(broken.marks["L"] == tree.marks["L"])
        }
    }
}

/// Indexing it was paused or abandoned halfway. Nothing changed on the NAS, so it
/// isn't a problem to look at.
@Test func folderThatWasNeverFinishedIsPartlyIndexed() throws {
    var tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/A", .stale)
    #expect(tree.marks == ["L": .partlyIndexed, "L/A": .partlyIndexed])
}

/// Expanding a folder during a job finds folders that the job reads later. They are
/// chosen like the one they are in.
@Test func folderFoundInAWaitingOneWaitsToo() throws {
    var tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/A", .indexing)
    try tree.add("L/A/New", .notIndexed, isChosen: true)
    try tree.add("L/A/New/Deep", .notIndexed, isChosen: true)
    #expect(tree.marks == [
        "L": .waiting(.some), "L/A": .waiting(.nothing),
        "L/A/New": .waiting(.nothing), "L/A/New/Deep": .waiting(.nothing),
    ])
    let marks = FolderTreeMarks(parentFirst: tree.folders)
    #expect(tree.folders.allSatisfy { marks.hasUnfinished(in: $0) })
}

/// The job reads none of these.
@Test func folderThatTheJobLeavesOutDoesNotWait() throws {
    // An automatic job leaves out what isn't chosen.
    var tree = Tree()
    try tree.add("L", .indexing)
    try tree.add("L/Not chosen", .notIndexed)
    try tree.add("L/Not chosen/Sub", .notIndexed, isChosen: true)
    #expect(tree.marks == [
        "L": .notIndexed, "L/Not chosen": .notIndexed, "L/Not chosen/Sub": .notIndexed,
    ])
    // It skips everything inside a folder that it couldn't read.
    tree = Tree()
    try tree.add("L", .indexing)
    try tree.add("L/Bad", .notIndexed, failure: .timedOut, isChosen: true)
    try tree.add("L/Bad/Sub", .notIndexed, isChosen: true)
    #expect(tree.marks["L/Bad/Sub"] == .notIndexed)
    #expect(tree.marks["L"] == .notIndexed)
    // It doesn't look for a missing one, which counts for nothing.
    tree = Tree()
    try tree.add("L", .indexing, checked: true)
    try tree.add("L/Gone", .notIndexed, isMissing: true, isChosen: true)
    #expect(tree.marks == ["L": .waiting(.everything), "L/Gone": .needsALook(.missing)])
    // It has read the first one already.
    tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/New", .notIndexed, isChosen: true)
    #expect(tree.marks == ["L": .partlyIndexed, "L/New": .notIndexed])
}

@Test func triangleWinsOverWhatIsInside() throws {
    var tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/A", .stale, checked: true)
    try tree.add("L/A/Now", .indexing)
    #expect(tree.marks == [
        "L": .waiting(.some), "L/A": .needsALook(.mayHaveChanged), "L/A/Now": .waiting(.nothing),
    ])
    let marks = FolderTreeMarks(parentFirst: tree.folders)
    #expect(marks.mark(for: tree.folders[1], isBeingRead: true) == .needsALook(.mayHaveChanged))
}

@Test func missingFoldersCountForNothing() throws {
    var tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/A", .indexed)
    try tree.add("L/A/Gone", .stale, checked: true, isMissing: true)
    try tree.add("L/A/Gone/Sub", .notIndexed, failure: .timedOut, isMissing: true)
    #expect(tree.marks == [
        "L": .indexed, "L/A": .indexed,
        "L/A/Gone": .needsALook(.missing), "L/A/Gone/Sub": .needsALook(.missing),
    ])
}

/// While a job runs, the folder that is open is read more often than the tree.
@Test func newerFolderIsCombinedWithWhatIsKnownInside() throws {
    var tree = Tree()
    try tree.add("L", .indexing)
    try tree.add("L/A", .indexing)
    try tree.add("L/A/Sub", .notIndexed)
    try tree.add("L/B", .indexing)
    let marks = FolderTreeMarks(parentFirst: tree.folders)
    func finished(_ index: Int) throws -> Folder {
        var folder = tree.folders[index]
        try folder.finishIndexing(at: 5)
        return folder
    }
    #expect(marks.mark(for: try finished(1)) == .partlyIndexed)
    #expect(marks.mark(for: try finished(3)) == .indexed)
}

/// Decides whether Index Folder has anything left to do in a folder.
@Test func treeTellsWhatIsLeftInAFolder() throws {
    var tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/Done", .indexed)
    try tree.add("L/Done/Gone", .notIndexed, isMissing: true)
    try tree.add("L/Partly", .indexed)
    try tree.add("L/Partly/Sub", .stale, checked: true)
    try tree.add("L/New", .notIndexed)
    try tree.add("L/Bad", .stale, checked: true, failure: .timedOut)
    // Left behind by a paused job.
    try tree.add("L/Paused", .indexing)
    try tree.add("L/Again", .indexing, checked: true)
    let marks = FolderTreeMarks(parentFirst: tree.folders)
    let left = tree.folders.filter { marks.hasUnfinished(in: $0) }.map(\.path.displayPath)
    #expect(left == ["L", "L/Partly", "L/Partly/Sub", "L/New", "L/Bad", "L/Paused", "L/Again"])
    let indexed = tree.folders.filter { marks.hasIndexed(in: $0) }.map(\.path.displayPath)
    #expect(indexed == ["L", "L/Done", "L/Partly", "L/Partly/Sub", "L/Bad"])
}

/// The text of a folder without photos needs it (features/browsing/subfolders.feature).
@Test func theSubfoldersHaveAMarkWithoutTheFolderItself() throws {
    var tree = Tree()
    try tree.add("L", .indexed)
    try tree.add("L/Nothing", .indexed)
    try tree.add("L/None", .indexed)
    try tree.add("L/None/New", .notIndexed)
    try tree.add("L/Some", .indexed)
    try tree.add("L/Some/New", .notIndexed)
    try tree.add("L/Some/Done", .indexed)
    try tree.add("L/Waits", .indexed)
    try tree.add("L/Waits/New", .indexing)
    try tree.add("L/Top", .notIndexed)
    try tree.add("L/Top/Done", .indexed)
    let marks = FolderTreeMarks(parentFirst: tree.folders)
    func mark(_ path: String) throws -> FolderMark? {
        marks.markOfSubfolders(of: try #require(tree.folders.first { $0.path.displayPath == path }))
    }
    #expect(try mark("L/Nothing") == nil)
    #expect(try mark("L/None") == .notIndexed)
    #expect(try mark("L/Some") == .partlyIndexed)
    #expect(try mark("L/Waits") == .waiting(.nothing))
    #expect(try mark("L/Top") == .indexed)
}
