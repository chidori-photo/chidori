Feature: Explicit index scope
  Indexing covers only the selected scope. Unselected folders remain Not indexed
  and are never silently walked (decision 0015).

  @domain
  Scenario: Index everything marks the root and known folders as indexing
    Given a catalog with a root folder and subfolders "2024" and "Other"
    When I choose index everything
    Then the root folder and its known subfolders are indexing

  @domain
  Scenario: Selecting a folder covers the folder and its descendants only
    Given a catalog with a root folder and subfolders "2024", "2024/Trip" and "Other"
    When I choose to index "2024"
    Then "2024" and "2024/Trip" are indexing
    And "Other" remains not indexed

  @domain
  Scenario: Selecting an unknown folder is rejected
    Given a catalog with a root folder
    When I choose to index an unknown folder
    Then it is rejected as not found
    And no folder changes state

  @domain
  Scenario: A folder already indexing is left as indexing
    Given a catalog with a root folder and subfolder "2024" is indexing
    When I choose to index "2024"
    Then "2024" remains indexing without an illegal transition
