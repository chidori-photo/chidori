// Covers system invariant S1 in docs/ARCHITECTURE.md: chidori never deletes or changes an original.
import Foundation
import Testing

/// Whatever deletes, moves, copies or writes a file, or changes its details.
private let writesFiles = [
    #"\b(removeItem|trashItem|recycle|replaceItem\w*|moveItem|copyItem|linkItem)\("#,
    #"\b(createFile|createDirectory|createSymbolicLink|setAttributes|setResourceValues?)\("#,
    #"\.write\(to"#, "forWriting", "forUpdating", "OutputStream", "DestinationCreateWithURL", #"CGDataConsumer\(url"#,
    #"\b(unlink|unlinkat|rmdir|renameat|renameatx_np|renamex_np|clonefile|copyfile|mkdir|fopen)\("#,
    #"\b(f?truncate|pwrite|f?chmod|f?setxattr|f?removexattr|f?utimes|utimensat|futimens)\("#,
    #"\bO_(WRONLY|RDWR|CREAT|TRUNC)\b"#,
]

/// The files that may do so. Except for `LocalFileMover`, none of them gets the path of an
/// original; `LocalFileMover` does, because it is the rename-only port, and it can never replace
/// or write a file.
private let exceptions = [
    // The folders for the catalog and the thumbnails on the Mac.
    "ChidoriApp/App/AppEnvironment.swift",
    "ChidoriApp/App/OpenedThumbnailCache.swift",
    // Its `unlink` is about a list in memory.
    "ChidoriApp/Browser/RecencyList.swift",
    // Backups of the catalog. On the NAS, only in the backup folder, which can't be in the library.
    "ChidoriFileSystem/Backups/SystemBackupFileStore.swift",
    "ChidoriFileSystem/Backups/SystemICloudCopyStore.swift",
    // Renames originals, and never replaces them. It can only rename, and checks the volume and
    // mounting first.
    "ChidoriFileSystem/Files/LocalFileMover.swift",
    // Thumbnails on the Mac.
    "ChidoriFileSystem/Thumbnails/LocalThumbnailFileStore+StoredKeys.swift",
    "ChidoriFileSystem/Thumbnails/LocalThumbnailFileStore.swift",
    // The catalog on the Mac.
    "ChidoriPersistence/Catalog/CatalogDatabase+Backup.swift",
    "ChidoriPersistence/Catalog/CatalogDatabase+File.swift",
    // The event log on the Mac. It only gets the folder of the catalog.
    "ChidoriPersistence/EventLog/EventLogDatabase.swift",
    // The list of the thumbnails.
    "ChidoriPersistence/ThumbnailCache/SelfRepairingThumbnailCacheIndex.swift",
]

/// `OriginalsStayUnchangedTests` compares real files, but only after what it does with them. So this one
/// looks for code that could do more. Before you add a file to `exceptions`, make sure that no original
/// can get there.
@Test(.disabled(if: ProcessInfo.processInfo.environment["CHIDORI_MUTANT"] != nil, "just mutants adds code that writes files"))
func noOtherCodeOfTheAppCanDeleteOrChangeAFile() throws {
    #expect(try sourceFiles(containing: writesFiles) == exceptions)
}
