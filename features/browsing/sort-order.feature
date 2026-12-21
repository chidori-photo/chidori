Feature: Folder sort orders and reshuffle
  Folder contents can be ordered by filename, capture date, date added or a
  stable random order, and random order can be reshuffled for the current
  folder without changing item identity.

  @domain
  Scenario: Each sort order has deterministic tie-breakers
    Given media items with different filenames, capture dates, dates added and random keys
    When they are sorted by filename, capture date, date added and random
    Then each order is deterministic
    And capture date and date added are newest first with missing dates last
    And ties fall back to canonical filename then item ID

  @persistence
  Scenario: Sort queries use covering indexes and survive migration
    Given a catalog upgraded from schema v6
    When folder IDs are queried in each sort order
    Then the query plan uses the matching folder index without a temporary sort
    And existing items and labels are preserved

  @services
  Scenario: Fake and GRDB adapters return the same order for every sort
    Given a folder with items and a child folder with its own items
    When folder IDs and paged contents are requested in each sort order
    Then both adapters return the same deterministic order
    And files with missing capture dates sort last

  @services
  Scenario: Reshuffle assigns new random keys atomically within one folder
    Given a folder with items and another folder with items
    When the current folder is reshuffled with a seed
    Then every item in the folder receives a new random key
    And item identity and the other folder's keys stay unchanged
    And an invalid random-key assignment rolls back every change

  @ui
  Scenario: The app changes sort order, persists it and reshuffles
    Given an open folder with items sorted by filename and a selected item
    When the user chooses random order or reshuffles the folder
    Then the folder snapshot and paged items use the chosen order
    And the selected item stays selected
    And the next app model loads the persisted sort order
