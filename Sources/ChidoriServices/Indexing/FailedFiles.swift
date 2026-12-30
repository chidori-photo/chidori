import ChidoriDomain

/// Files that couldn't be hashed. They don't hold up matching, and aren't tried again unless they change.
struct FailedFiles: Sendable {
    private struct File: Hashable {
        let pathKey: String
        let size: Int64
        let modifiedSecond: Int64

        init(_ file: ListedFile) {
            pathKey = file.path.canonicalKey
            size = file.fileSize
            modifiedSecond = KnownFile.second(of: file.modifiedAt)
        }
    }

    private var files: Set<File> = []
    /// The size of each of them once, in order, because matching asks for the next one again and again.
    private var sizes: [Int64] = []

    mutating func insert(_ file: ListedFile) {
        files.insert(File(file))
        let index = firstIndex(ofSizeFrom: file.fileSize)
        if index == sizes.count || sizes[index] != file.fileSize { sizes.insert(file.fileSize, at: index) }
    }

    /// Whether hashing this file has failed. If it changed since, it is another one.
    func contains(_ file: ListedFile) -> Bool {
        files.contains(File(file))
    }

    /// The next larger size of a file that couldn't be hashed.
    func nextSize(after size: Int64) -> Int64? {
        guard size < .max else { return nil }
        let index = firstIndex(ofSizeFrom: size + 1)
        return index < sizes.count ? sizes[index] : nil
    }

    /// Where the first size is that is at least this one, by halving what is left. `sizes.count` if none is.
    private func firstIndex(ofSizeFrom size: Int64) -> Int {
        var low = 0
        var high = sizes.count
        while low < high {
            let middle = (low + high) / 2
            if sizes[middle] < size { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
