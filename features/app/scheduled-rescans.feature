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
  Scenario: Scheduled rescans run periodically while the shell is active
    Given an indexed folder with cataloged items
    When the scheduled rescan loop becomes due
    Then the indexed folder is rescanned without hashing on the main thread

  @ui
  Scenario: A missed scheduled rescan retries after the blocker clears
    Given the volume is unavailable when a scheduled rescan is due
    When the volume becomes available again
    Then the scheduled rescan runs without waiting another full interval
