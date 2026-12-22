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

  @ui
  Scenario: The disconnect message stays after the volume comes back
    Given the volume disconnected while indexing and came back at once
    When the library refreshes, I open another folder, or the volume disconnects and comes back again
    Then I still see that the volume disconnected while indexing

  @ui
  Scenario: Dismissing the disconnect message
    Given I see that the volume disconnected while indexing
    When I dismiss the message
    Then the message is gone and stays gone when the library refreshes
    And I can still resume indexing

  @ui
  Scenario: Resuming indexing removes the disconnect message
    Given I see that the volume disconnected while indexing
    When I resume indexing
    Then the message is gone
    But if the volume disconnects again, I see the message again

  @ui
  Scenario: The disconnect message stays when indexing can't resume yet
    Given I see that the volume disconnected while indexing
    And the volume is not mounted
    When I try to resume indexing and the volume comes back later
    Then I still see that the volume disconnected while indexing
