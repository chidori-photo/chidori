Feature: Missing media items and external change state
  Rescans need to keep missing items distinct from present ones without
  merging duplicates or losing stable identity. Missing items can be marked,
  restored at the same path, or adopted at a new path with a quick fingerprint.

  @persistence
  Scenario: Marking items missing is transactional
    Given a folder with present media items
    When I mark items missing
    Then those items read as missing
    And an unknown item ID fails with media item not found without changing other items

  @persistence
  Scenario: Restoring a missing item at the same path preserves identity
    Given a missing media item
    When I upsert the same canonical path with the same size and modification time
    Then the item is present again with the same ID, random key and date added
    But another file at that path gets a new item next to it

  @persistence
  Scenario: Adopting a missing item at a new path validates identity and collisions
    Given a missing item and a new path directly under a target folder
    When I adopt the item with new metadata and a quick fingerprint
    Then the item is present in that target folder at the new path with the same ID, random key and date added
    And adopting an unknown or non-missing item is rejected
    And the item replaces a provisional item at that path even if its spelling differs
    And a path of another present item, a misplaced or wrong-parent-spelling path or an invalid identity field is rejected without mutation
