Feature: Folder sort orders and reshuffle
  Folder contents can be ordered by filename, capture date, date added or a
  stable random order, and random order can be reshuffled for the current
  folder without changing item identity. Every media item keeps a persisted
  random key, so random order stays the same across sessions.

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

  @services
  Scenario: Reshuffling while new photos arrive
    Given chidori is adding a new photo to the open folder
    When I reshuffle the folder
    Then all its photos are shuffled, including the new one

  @ui
  Scenario: The app changes sort order, persists it and reshuffles
    Given an open folder with items sorted by filename and a selected item
    When the user chooses random order or reshuffles the folder
    Then the folder snapshot and paged items use the chosen order
    And the selected item stays selected
    And the next app model loads the persisted sort order

  @domain
  Scenario: The same seed produces the same key
    Given two SplitMix64 generators seeded with the same value
    When each generates a random key
    Then both keys are equal
    And the key is 63-bit non-negative

  @domain
  Scenario: Different seeds produce different keys
    Given two SplitMix64 generators seeded with different values
    When each generates a random key
    Then the keys differ

  @domain
  Scenario: A negative random key cannot exist
    Given the value -1 as a prospective random key
    When I try to construct a random key from it
    Then construction fails
