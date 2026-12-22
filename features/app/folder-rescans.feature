Feature: App rescans folders for external changes
  Opening an indexed folder checks it for external changes without hashing,
  while scheduled rescans pick up renames, missing files and new items across
  indexed folders.

  @ui
  Scenario: Opening an indexed folder refreshes external changes without hashing
    Given an indexed folder with cataloged items
    And a new file appears on disk outside chidori
    When I open the folder
    Then the new file appears in the folder contents
    And the quick content hasher is not called
    And the filesystem work does not run on the main thread

  @ui
  Scenario: Opening an unchanged folder refreshes nothing after the rescan
    Given an indexed folder with cataloged items
    And nothing changed on disk
    When I open the folder
    Then the folder list is not read again after the rescan
    And the grid is not reloaded after the rescan
    And thumbnails that failed earlier can be requested again

  @ui
  Scenario: Item changes reload only the open folder's contents
    Given an indexed folder with cataloged items
    And a file is added, changed, removed or restored outside chidori
    When I open the folder
    Then its contents show the change
    And the folder list is not read again after the rescan

  @ui
  Scenario: A new subfolder reloads only the folder list
    Given an indexed folder with cataloged items
    And a new subfolder appears on disk outside chidori
    When I open the folder
    Then the new subfolder appears in the folder list as not indexed
    And the coverage counts the new subfolder
    And the grid is not reloaded after the rescan

  @ui
  Scenario: A new subfolder appears even if I change the sort order during the refresh
    Given an indexed folder with a new subfolder on disk
    When I open the folder and change its sort order before the refresh ends
    Then the new subfolder appears in the folder list

  @ui
  Scenario: Changes in a folder I left do not reload the open folder
    Given an indexed folder whose rescan is still running
    When I open another folder
    And the first rescan finds a new file
    Then the other folder stays open and is not reloaded
    And the new file appears when I open the first folder again

  @ui
  Scenario: Reopening a folder during its rescan keeps the rescanned contents
    Given an indexed folder whose rescan is still running
    When I open the same folder again
    And the rescan finds a new file before the folder's items finish loading
    Then the new file stays in the folder contents

  @ui
  Scenario: A color label set while a folder reopens stays visible
    Given an open indexed folder with no changes on disk
    When I open the same folder again
    And I give the folder a color label before its items finish loading
    Then the folder header keeps showing the color label

  @ui
  Scenario: Opening an unindexed folder does not rescan it
    Given a not-indexed folder
    When I open the folder
    Then it remains not indexed
    And the filesystem is not listed for that folder

  @ui
  Scenario: Scheduled rescan picks up renamed and missing files
    Given an indexed folder with cached fingerprints
    And one file is renamed and another disappears outside chidori
    When I rescan indexed folders for scheduled work
    Then the renamed file keeps its item identity
    And the disappeared file is shown as missing

  @ui
  Scenario: Scheduled rescans run periodically while the shell is active
    Given an indexed folder with cataloged items
    When the scheduled rescan loop becomes due
    Then the indexed folder is rescanned without hashing on the main thread

  @ui
  Scenario: A missed scheduled rescan retries after the blocker clears
    Given the volume is unavailable when a scheduled rescan is due
    When the volume becomes available again
    Then the scheduled rescan runs without waiting another full interval

  @ui
  Scenario: A failed folder-open rescan marks the folder stale and reports the rescan error
    Given an indexed folder whose volume becomes unavailable
    When I open the folder
    Then the folder becomes stale with its cataloged items kept
    And the rescan error explains the volume is unavailable
    And no indexing error is reported

  @ui
  Scenario: An interrupted folder-open rescan shows the folder's current state
    Given an indexed folder with cataloged items
    When its folder-open rescan is cancelled or the folder's index state changed meanwhile
    Then the folder list and the folder contents show the folder as stale
    And no rescan error is reported
