Feature: Quick content fingerprint and rename/move matching
  The quick fingerprint samples at most three 64 KiB ranges (head, middle and
  tail, or the whole file when smaller) with SHA-256, and the pure matcher
  auto-adopts a rename or move only for unambiguous one-to-one matches.

  @filesystem
  Scenario: Quick fingerprint hashes the whole file when small
    Given a regular file no larger than three 64 KiB samples
    When I compute its quick fingerprint
    Then the fingerprint records its byte size and SHA-256 over the whole file
    And an empty file hashes the empty byte sequence

  @filesystem
  Scenario: Quick fingerprint samples head, middle and tail for large files
    Given a regular file larger than three 64 KiB samples
    When I compute its quick fingerprint
    Then the hash covers the head, middle and tail 64 KiB ranges in order
    And a change outside those sampled ranges leaves the fingerprint unchanged
    And a change inside a sampled range changes the fingerprint

  @filesystem
  Scenario: Quick fingerprint rejects unreadable or non-regular paths
    Given a missing path, a directory, a symlink or a non-regular entry
    When I compute its quick fingerprint
    Then it fails with a typed error

  @filesystem @services
  Scenario Outline: A file that isn't the expected one gets no fingerprint
    Given a file whose size and modification time I know
    When another file <replaces it>
    Then its quick fingerprint fails with a typed error
    But a modification time that differs by less than a second is accepted

    Examples:
      | replaces it                         |
      | takes its place before it is read   |
      | is written into it while it is read |

  # Only a real NAS shows this. The tests look at whether reading uses the Mac's memory.
  @filesystem @imaging
  Scenario: A photo that took the place of another is never taken for the old one
    Given chidori has read a photo on my NAS
    And another photo with the same size and modification time has taken its place there
    When chidori reads that photo again
    Then its fingerprint, its details and its picture are those of the photo that is there now

  @domain
  Scenario: Rename and move matching only adopts unambiguous one-to-one matches
    Given missing media items and new paths with quick fingerprints
    When I match them
    Then a unique missing item and unique new path with the same fingerprint match
    And duplicate missing items or duplicate new paths for the same fingerprint do not match
    And candidates with missing fingerprints or different sizes do not match
    And duplicate item IDs or new paths in the input are rejected
