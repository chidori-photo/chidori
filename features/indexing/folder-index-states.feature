Feature: Folder index state
  Every folder records whether it is covered by the catalog so partial
  coverage is explicit and honest.

  @domain
  Scenario: A folder moves from not indexed to indexed
    Given a folder in the not indexed state
    When indexing starts and completes successfully
    Then the folder moves to indexing
    And then to indexed

  @domain
  Scenario: An indexed folder can become stale and be reindexed
    Given a folder in the indexed state
    When external changes make it stale
    Then the folder moves to stale
    And it can move back to indexing

  @domain
  Scenario: Illegal state transitions are refused
    Given a folder in the not indexed state
    When I try to move it directly to indexed or stale
    Then the transition is refused
    And the folder keeps its not indexed state

  @domain
  Scenario: Interrupted indexing can be resumed from stale
    Given a folder in the indexing state
    When indexing is interrupted
    Then the folder moves to stale
    And indexing can resume from stale

  @persistence
  Scenario: Marking a folder stale follows legal index state transitions
    Given an indexed folder
    When I mark it stale
    Then it is stale
    And marking a not-indexed folder stale is rejected
