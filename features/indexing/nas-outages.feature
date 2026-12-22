Feature: NAS outages during indexing
  A listing or decode failure on an unmounted volume is a disconnect, not a
  missing folder or an unsupported file. It interrupts the job, which can
  resume after the volume is back.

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
