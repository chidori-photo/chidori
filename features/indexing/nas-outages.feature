Feature: NAS outages during indexing
  When the NAS is gone, good folders and files fail too. That is a disconnect,
  not a bad folder or an unsupported file. It interrupts the job, which can
  resume after the volume is back.

  @services
  Scenario: Disconnect during a walk interrupts safely without losing indexed items
    Given a running index job with some folders already indexed
    And a later folder listing fails and the mount path no longer resolves
    When the indexer runs the next job
    Then it fails as volume disconnected for that folder
    And the job is interrupted and no folder is recorded as failed
    And already indexed folders and items remain intact
    And after reconnecting, resuming the job completes without losing those items

  @services
  Scenario Outline: An outage isn't mistaken for bad folders
    Given folders that seem to be missing or locked, or can't be read
    And <outage>
    When I index everything
    Then I see that the volume disconnected
    And no folder is shown as failed
    And after reconnecting, I can resume indexing until it completes

    Examples:
      | outage                                        |
      | the volume is no longer mounted               |
      | the volume disconnected and is mounted again  |
      | the NAS doesn't answer                        |
      | none of the files that were there is found    |

  @services
  Scenario: A folder counts as bad while the NAS answers
    Given a folder that can't be read
    When a file that was read before can still be read from the NAS
    Then only that folder is shown as failed
    And neither a deleted file nor the bad folder's own files decide this

  @filesystem
  Scenario Outline: Some errors always mean a disconnect
    Given listing a folder or reading a file fails with <error>
    Then it is a disconnect: <disconnect>

    Examples:
      | error                   | disconnect                            |
      | "not connected"         | yes                                   |
      | "timed out"             | yes                                   |
      | "not found"             | only if the NAS doesn't answer either |
      | "permission denied"     | only if the NAS doesn't answer either |
      | any other network error | only if the NAS doesn't answer either |

  @filesystem
  Scenario: A NAS that stopped answering doesn't hold anything up
    Given the NAS doesn't answer
    When chidori checks the connection
    Then the check gives up after the time limit
    And pausing ends it at once

  @services
  Scenario: Disconnect during metadata decoding interrupts without a false unsupported item
    Given a folder listing succeeds and the volume unmounts during photo decoding
    When the indexer runs the next job
    Then it fails as volume disconnected rather than recording unsupported
    And the folder stays not indexed and the job stays interrupted
    And after reconnecting, resuming indexes the photo

  @services
  Scenario: An orphaned running job is interrupted before reporting a missing volume
    Given a catalog whose job was left running with folders indexing
    And the root volume is not mounted
    When the indexer runs the next job
    Then the orphan job is interrupted with its folders not indexed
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
