/// Which folders a check of all folders has to list, from their modification times. Only a stub so far.
public struct FolderLook: Sendable {
    public enum Answer: Equatable, Sendable {
        case time(Int64)
        case unknown
        case failed
    }

    public init() {}

    public func hasAsked(_ folderID: Int64) -> Bool { false }
    public func seemsChanged(_ folderID: Int64) -> Bool { false }
    public func hasToList(_ folderID: Int64) -> Bool { true }
    public var foundChanges: Bool { false }
    public func timeToKeep(_ folderID: Int64) -> Int64? { nil }
    public mutating func note(_ answer: Answer, of folder: Folder, askedAt time: Int64, isDone: Bool) {}
    public mutating func choosePart(of folders: [Folder], lastCheckAt: Int64?, goingOnSince start: Int64?, at now: Int64) {}
    public static func mayStillChange(fileModifiedAt time: Int64, at now: Int64) -> Bool { false }
}
