Feature: Immutable folder ID snapshots
  A grid or filmstrip renders from an immutable ordered list of media item IDs
  instead of holding every media item model object.

  @domain
  Scenario: An ID snapshot holds only positive unique item IDs
    Given a folder ID and ordered media item IDs
    When an ID snapshot is built
    Then its count and subscripts match the ordered IDs
    And a non-positive folder ID or item ID is rejected
    And duplicate item IDs are rejected

  @services
  Scenario: The folder snapshot use case reads ordered IDs for a known folder
    Given a catalog folder with items stored under canonical paths
    When the folder ID snapshot use case runs
    Then the snapshot IDs are ordered by canonical path and then item ID
    And a missing folder reports folderNotFound
    And corrupt stored IDs report invalidStoredData

  @persistence
  Scenario: Catalog adapters answer folder ID snapshots with the same order
    Given a catalog with items inserted out of canonical order
    When the fake and GRDB adapters list IDs for that folder
    Then both return the same canonical-path order
    And the snapshot query uses a covering folder/canonical index
