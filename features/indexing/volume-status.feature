Feature: Volume availability during indexing
  chidori detects an unmounted or disconnected NAS volume as a typed state
  instead of hanging or treating files as missing, and resumes indexing once
  the volume is reachable again.

  @services
  Scenario: Reporting whether the root volume is currently mounted
    Given a catalog with a root folder on a tracked volume
    When I query volume status
    Then it is available with its volume ID and normalized identity when a mount path resolves
    And it is unavailable when the mount resolver has no path
    And without a root folder the query fails as root folder not found
    And a missing stored volume fails as invalid stored data

  @services
  Scenario: Disconnect during a walk interrupts safely without losing indexed items
    Given a running index job with some folders already indexed
    And a later folder listing fails because the volume is unavailable
    When the indexer runs the next job
    Then it fails as volume disconnected for that folder
    And the job is interrupted with in-progress folders stale
    And already indexed folders and items remain intact
    And after reconnecting, resuming the job completes without losing those items
