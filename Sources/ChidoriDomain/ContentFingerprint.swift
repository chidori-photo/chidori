/// A lazy content fingerprint: file size plus a sampled SHA-256 digest.
///
/// Decision 0009 defines the quick hash as the file size plus SHA-256 over up
/// to three 64 KiB samples. Fingerprints are nullable and non-unique on media
/// items; duplicates remain distinct items (domain invariant D17). `sha256` is
/// 64 lowercase hexadecimal characters so equal content compares equal.
public struct ContentFingerprint: Hashable, Sendable {
    public let fileSize: Int64
    public let sha256: String

    public init(fileSize: Int64, sha256: String) throws {
        guard fileSize >= 0 else {
            throw CatalogError.invalidContentFingerprint
        }
        let scalars = Array(sha256.unicodeScalars)
        guard scalars.count == 64,
              scalars.allSatisfy({ scalar in
                  (scalar.value >= 48 && scalar.value <= 57)
                      || (scalar.value >= 97 && scalar.value <= 102)
              }) else {
            throw CatalogError.invalidContentFingerprint
        }
        self.fileSize = fileSize
        self.sha256 = sha256
    }
}
