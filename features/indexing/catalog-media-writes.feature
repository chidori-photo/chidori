Feature: Catalog folder and media item writes for indexing
  The indexer records discovered folders and indexed media items through the
  catalog writer, preserving stable item identity when a known path is updated.

  @persistence
  Scenario: Discovering a child folder is idempotent and preserves its state
    Given a catalog with a root folder
    When I register a child folder under the root
    Then the folder is stored under the root and its volume
    And registering the same path again returns the same folder without resetting its index state
    But a folder that isn't indexed is indexed when an index job finds it
    And a missing parent folder is rejected

  @persistence
  Scenario: Upserting media items inserts new paths with domain technical metadata
    Given a catalog with a root folder and a child folder
    When I upsert photo, video and unsupported media item drafts
    Then each is readable in its folder in stable ID order
    And kind-specific technical metadata and paths are preserved

  @persistence
  Scenario: Re-indexing a known path preserves stable identity
    Given a catalog with an indexed media item
    When I upsert the same canonical path with updated metadata
    Then the item keeps its ID and date added
    And its metadata, size and modification time are updated
    And a cached quick fingerprint is kept only while the size and, to the second, the modification time are unchanged

  @persistence
  Scenario: A photo or folder in a new spelling is the same one
    Given a stored photo at Library/2024/photo.jpg
    When I upsert a draft whose canonical key matches but display spelling differs
    Then the stored photo gets the new spelling and keeps its identity
    And a folder registered in a new spelling gets it too, with everything below it

  @persistence
  Scenario: Colliding and misplaced media are rejected
    Given a stored photo at Library/2024/photo.jpg
    When case or normalization variants are in one batch
    Then they collide instead of merging
    And a draft path that is not a direct child of its folder or a folder whose parent spelling differs is rejected
    And a failing draft rolls back earlier drafts in the same batch

  @persistence
  Scenario: Stored media items are validated when read
    Given a stored row with a non-canonical path, mismatched kind and metadata, invalid codec or an invalid quick hash
    When I read media items for its folder
    Then the read fails as invalid stored data
    And corrupt volume or folder rows fail ID lookups as invalid stored data
