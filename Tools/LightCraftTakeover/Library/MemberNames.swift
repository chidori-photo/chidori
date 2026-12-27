/// The names that the members of an object can have.
///
/// In a file without a checksum, one damaged letter in a name would otherwise drop a photo's
/// label without a word.
struct MemberNames: Sendable {
    private let names: [StaticString]
    /// This many of them are in every such object; they come first.
    private let requiredCount: Int

    init(always: [StaticString], sometimes: [StaticString] = []) {
        names = always + sometimes
        requiredCount = always.count
        precondition(names.count < 64, "`Found` has a bit for each name")
    }

    private func place(of key: JSONReader.Key, from start: Int) -> Int? {
        var place = start
        for _ in names {
            if place >= names.count { place = 0 }
            if names[place] ~= key { return place }
            place += 1
        }
        return nil
    }

    /// The same check for an object whose names were collected before. The first name in the
    /// alphabet is refused, so that the same file always gets the same answer.
    func check(_ found: some Collection<String>, file: String) throws {
        let known = names.map { "\($0)" }
        if let name = Set(found).subtracting(known).min() { throw LibraryRefusal.unknownKey(file: file, name) }
        if let name = Set(known.prefix(requiredCount)).subtracting(found).min() {
            throw LibraryRefusal.missingKey(file: file, name)
        }
    }

    /// Which names an object has had so far.
    struct Found {
        private var bits: UInt64 = 0
        /// Where to look first. LightCraft always writes them in the same order.
        private var next = 0

        /// Refuses the name of a member if it isn't known, or was there already.
        mutating func add(_ key: JSONReader.Key, of known: MemberNames, file: String) throws {
            guard let place = known.place(of: key, from: next) else {
                throw LibraryRefusal.unknownKey(file: file, key.source)
            }
            guard bits & 1 << place == 0 else { throw LibraryRefusal.repeatedKey(file: file, key.source) }
            bits |= 1 << place
            next = place + 1
        }

        /// Refuses the object if a name is missing that LightCraft always writes.
        func finish(_ known: MemberNames, file: String) throws {
            // The first zero.
            let missing = (~bits).trailingZeroBitCount
            guard missing >= known.requiredCount else {
                throw LibraryRefusal.missingKey(file: file, "\(known.names[missing])")
            }
        }
    }
}
