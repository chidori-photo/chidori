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
