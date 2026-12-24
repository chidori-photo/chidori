Feature: Folder sort orders
  Folder contents can be ordered by filename, capture date or date added, or
  shown in random order, which random-order.feature describes. The choice is
  kept.

  @domain
  Scenario: Each sort order has deterministic tie-breakers
    Given media items with different filenames, capture dates and dates added
    When they are sorted by filename, capture date and date added
    Then each order is deterministic
    And capture date and date added are newest first with missing dates last
    And ties fall back to canonical filename then item ID

  @persistence
  Scenario: Sort queries use covering indexes
    When folder IDs are queried in each sort order
    Then the query plan uses the matching folder index without a temporary sort

  @services
  Scenario: Fake and GRDB adapters return the same order for every sort
    Given a folder with items and a child folder with its own items
    When folder IDs and paged contents are requested in each sort order
    Then both adapters return the same deterministic order
    And files with missing capture dates sort last

  @ui
  Scenario: The app changes sort order, persists it and reshuffles
    Given an open folder with items sorted by filename and a selected item
    When the user chooses random order or reshuffles the folder
    Then the folder snapshot and paged items use the chosen order
    And the selected item stays selected
    And the next app model loads the persisted sort order

  @ui
  Scenario: VoiceOver says the new order
    Given an open folder
    When I choose another sort order, or shuffle the photos again
    Then VoiceOver says how they are sorted now
    But not when I open a folder in the order that I chose before
