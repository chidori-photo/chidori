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
  Scenario Outline: A folder whose indexing stopped looks indexed only if it was
    Given a folder in the indexing state that <history>
    When indexing stops before the folder is finished
    Then the folder is shown as <state>
    And it can be indexed again

    Examples:
      | history                             | state       |
      | was never indexed and has no items  | not indexed |
      | was never indexed but has new items | stale       |
      | was completely indexed before       | stale       |

  @domain
  Scenario: A folder that couldn't be read keeps the reason
    Given a folder that couldn't be read
    Then I can see why
    When it is indexed again
    Then the reason is gone

  @persistence
  Scenario: Marking a folder stale follows legal index state transitions
    Given an indexed folder
    When I mark it stale
    Then it is stale
    And marking a not-indexed folder stale is rejected
