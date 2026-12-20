Feature: Canonical path identity
  Paths keep their original spelling for display while a normalized comparison
  key makes identity stable across case and Unicode differences.

  @domain
  Scenario: Display spelling is preserved while canonical keys match
    Given a path "Café/Photo.JPG"
    When its comparison key is computed
    Then the display path remains "Café/Photo.JPG"
    And its comparison key equals the key of "Cafe\u0301/photo.jpg"

  @domain
  Scenario: Canonical keys are stable and idempotent
    Given a nested path containing CJK text and an emoji
    When its comparison key is computed twice
    Then both keys are the same
    And the key matches the key built from the canonical spelling

  @domain
  Scenario: Separators are normalized
    Given a relative path with repeated or trailing separators
    When it is parsed
    Then its display path and comparison key use single separators with no trailing separator

  @domain
  Scenario: Invalid relative paths are rejected
    Given a path that is empty, absolute, contains a NUL, or contains "." or ".." as a folder name
    When I parse it as a relative path
    Then it is rejected with a typed path error

  @domain
  Scenario: Case-only and normalization-only collisions stay explicit
    Given two files in the same folder whose names differ only by case or Unicode normalization
    When they are indexed
    Then they share a comparison key
    And the catalog reports a conflict instead of merging or overwriting them
