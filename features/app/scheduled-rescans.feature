Feature: Scheduled rescans
  Scheduled rescans pick up renames, missing files and new items across all
  indexed folders while the app is open.

  @ui
  Scenario: Scheduled rescan picks up renamed and missing files
    Given an indexed folder with cached fingerprints
    And one file is renamed and another disappears outside chidori
    When I rescan indexed folders for scheduled work
    Then the renamed file keeps its item identity
    And the disappeared file is shown as missing

  @ui
  Scenario: Scheduled rescan finds deleted folders and those that are back
    Given indexed folders, one of them with a subfolder
    When that folder is deleted outside chidori and a scheduled rescan runs
    Then the folder and its subfolder are shown as missing
    And the other folders are still checked
    When the folder is back and a scheduled rescan runs
    Then it is shown as indexed again with its photos
    And that works even if the folder above it isn't rescanned

  @services
  Scenario: Scheduled rescan updates a folder I opened during an outage
    Given an indexed folder that I opened while the NAS was disconnected
    And it is shown as stale
    When the NAS is back and a scheduled rescan runs
    Then the folder is shown as indexed with its current photos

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

  @services
  Scenario: A scheduled rescan hashes at most 50,000 files and saves when it ran
    Given an indexed folder with more than 50,000 files lacking fingerprints
    When a scheduled rescan finishes
    Then 50,000 files have fingerprints
    And the remaining files still have no fingerprint
    And the time of the scheduled rescan is saved for the volume

  @ui
  Scenario: I can stop a scheduled rescan without marking folders stale
    Given two indexed folders with files lacking fingerprints
    When a scheduled rescan hashes the first folder and I stop it while it is hashing the second
    Then both folders stay indexed
    And the hashes it already made are kept

  @services
  Scenario: A stopped scheduled rescan saves no rescan time
    Given an indexed folder with a file lacking a fingerprint
    When a scheduled rescan is stopped while it is hashing
    Then the folder stays indexed
    And no time is saved for the scheduled rescan

  @ui
  Scenario: Starting an index job during a scheduled rescan takes effect within one folder
    Given indexed folders with files lacking fingerprints and a folder that is not indexed
    When a scheduled rescan is hashing and I start indexing the unindexed folder
    Then the folder is indexed without waiting for the scheduled rescan to finish

  @ui
  Scenario: Opening a folder during a scheduled rescan shows its changes within one folder
    Given indexed folders with files lacking fingerprints
    And another indexed folder got a new file outside chidori
    When a scheduled rescan is hashing and I open that folder
    Then the folder shows the new file without waiting for the scheduled rescan to finish

  @ui
  Scenario: Scheduled rescan checks folders that were checked longest ago first
    Given two indexed folders, one checked before the other
    When a scheduled rescan runs
    Then the folder checked longest ago is checked first
