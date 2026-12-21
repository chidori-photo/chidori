Feature: Missing media items and external change state
  Rescans need to keep missing items distinct from present ones without
  merging duplicates or losing stable identity. Missing items can be marked,
  restored at the same path, or adopted at a new path with a quick fingerprint.

  @persistence
  Scenario: Schema v3 adds a present-by-default missing flag
    Given a version 2 catalog with an existing media item
    When the catalog is opened and migrated
    Then the existing media item is present
    And stored rows with a missing flag other than present or missing fail validation

  @persistence
  Scenario: Marking items missing is transactional
    Given a folder with present media items
    When I mark items missing
    Then those items read as missing
    And an unknown item ID fails with media item not found without changing other items

  @persistence
  Scenario: Restoring a missing item at the same path preserves identity
    Given a missing media item
    When I upsert the same canonical path again
    Then the item is present again with the same ID, random key and date added

  @persistence
  Scenario: Adopting a missing item at a new path validates identity and collisions
    Given a missing item and a new path directly under a target folder
    When I adopt the item with new metadata and a quick fingerprint
    Then the item is present in that target folder at the new path with the same ID, random key and date added
    And adopting an unknown or non-missing item is rejected
    And a canonical path collision, a misplaced or wrong-parent-spelling path or an invalid identity field is rejected without mutation

  @persistence
  Scenario: Marking a folder stale follows legal index state transitions
    Given an indexed folder
    When I mark it stale
    Then it is stale
    And marking a not-indexed folder stale is rejected
