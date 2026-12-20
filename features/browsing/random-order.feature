Feature: Stable random keys
  Every media item has a persisted 63-bit non-negative random key generated
  from SplitMix64 so random order is stable across sessions.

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
