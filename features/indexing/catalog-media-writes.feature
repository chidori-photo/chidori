Feature: Catalog folder and media item writes for indexing
  The indexer records discovered folders and indexed media items through the
  catalog writer, preserving stable item identity when a known path is updated.

  @persistence
  Scenario: Discovering a child folder is idempotent and preserves its state
    Given a catalog with a root folder
    When I register a child folder under the root
    Then the folder is stored under the root and its volume
    And registering the same path again returns the same folder without resetting its index state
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
    Then the item keeps its ID, random key and date added
    And its metadata, size and modification time are updated

  @persistence
  Scenario: Stored media items are validated when read
    Given a stored row with a non-canonical path, mismatched kind and metadata or an invalid quick hash
    When I read media items for its folder
    Then the read fails as invalid stored data
