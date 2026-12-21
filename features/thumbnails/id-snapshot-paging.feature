Feature: Paged ID snapshot browsing
  Folder contents load an immutable ID snapshot and only a page of media item
  models; visible cells request their missing items lazily.

  @services
  Scenario: Initial folder contents load the full snapshot and first item page
    Given a folder with five cataloged items and a page size of two
    When paged folder contents are loaded
    Then the snapshot contains all five ordered item IDs
    And the loaded items are the first two items in canonical order

  @services
  Scenario: Item metadata loads by requested ID
    Given a catalog with stored media items
    When item metadata is requested by ID
    Then found items follow the requested order
    And unknown IDs are skipped
    And non-positive IDs are rejected

  @ui
  Scenario: The browser lazily loads visible snapshot items
    Given the selected folder has five snapshot IDs and two loaded items
    When the grid requests two later snapshot IDs
    Then those items are merged into the loaded page in snapshot order
    And the grid data source still reports the full snapshot count
