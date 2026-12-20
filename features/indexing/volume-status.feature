Feature: Volume availability during indexing
  chidori reports whether the root volume currently resolves to an absolute
  mount path and treats a listing or decode failure on an unmounted volume as a
  disconnect rather than a missing folder or unsupported file, interrupting the
  job so it can resume after reconnect.

  @services
  Scenario: Reporting an available root volume
    Given a catalog with a root folder on a tracked volume
    And the mount resolver returns an absolute path for that volume
    When I query volume status
    Then it is available with the stored volume ID and normalized identity
    And the resolver was asked about the stored volume ID

  @services
  Scenario: Reporting an unavailable root volume
    Given a catalog with a root folder on a tracked volume
    And the mount resolver returns no path, an empty path, a whitespace-only path or a relative path
    When I query volume status
    Then it is unavailable with the stored volume ID and normalized identity

  @services
  Scenario: Volume status requires a root and a stored volume
    Given a catalog without a root folder
    When I query volume status
    Then it fails as root folder not found

  @services
  Scenario: Missing stored volume row fails volume status
    Given a root whose stored volume row is missing
    When I query volume status
    Then it fails as invalid stored data

  @services
  Scenario: Disconnect during a walk interrupts safely without losing indexed items
    Given a running index job with some folders already indexed
    And a later folder listing fails and the mount path no longer resolves
    When the indexer runs the next job
    Then it fails as volume disconnected for that folder
    And the job is interrupted with in-progress folders stale
    And already indexed folders and items remain intact
    And after reconnecting, resuming the job completes without losing those items

  @services
  Scenario: A listing error while the volume remains mounted stays a filesystem failure
    Given a folder whose listing fails with not found while the mount path still resolves
    When the indexer runs the next job
    Then it fails as file system failure for that folder and interrupts the job

  @services
  Scenario: Disconnect during metadata decoding interrupts without a false unsupported item
    Given a folder listing succeeds and the volume unmounts during photo decoding
    When the indexer runs the next job
    Then it fails as volume disconnected rather than recording unsupported
    And the folder stays stale and the job stays interrupted
    And after reconnecting, resuming indexes the photo

  @services
  Scenario: An orphaned running job is interrupted before reporting a missing volume
    Given a catalog whose job was left running with folders indexing
    And the root volume is not mounted
    When the indexer runs the next job
    Then the orphan job is interrupted with its folders stale
    And it fails as volume unavailable
    And after mounting the volume, resuming completes the job
