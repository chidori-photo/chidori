Feature: Index coverage reporting
  The progress and coverage query reports how many folders are indexed,
  queued/in progress, stale or not indexed across the catalog, along with the
  active job, so partial coverage is shown honestly.

  @services
  Scenario: Coverage counts folders by state and remaining work
    Given a catalog with folders in indexed, indexing, stale and not-indexed states
    When I query index coverage
    Then the counts match the folder tree
    And total and remaining folder counts reflect the unindexed folders
    And coverage is partial while any folder is not indexed
    And missing folders aren't counted
    And the folders that couldn't be read are listed

  @services
  Scenario: Coverage requires a root and reports the active job
    Given a catalog without a root folder
    When I query index coverage
    Then it fails as root folder not found
    Given a catalog with a queued or interrupted index job
    When I query index coverage
    Then coverage includes the active job and is not complete until the job finishes
