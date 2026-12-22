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

  @ui
  Scenario: The status measures what I chose
    Given I chose a group of folders and it is indexed
    And other folders in the library aren't indexed
    When I look at the status bar
    Then it says that everything I chose is indexed
    And an indexed folder shows no warning about other folders
    And Details still shows how many folders aren't indexed

  @ui
  Scenario: The status says when something I chose needs work
    Given I chose a group of folders
    When some of them are stale or not indexed yet
    Then the status bar says how many of the chosen folders are indexed
    And how many are stale

  @services
  Scenario: Coverage is complete when everything I chose is indexed
    Given I chose folder "A" and it is indexed, but not folder "C"
    When I query index coverage
    Then coverage is complete
    When a new folder is found inside "A"
    Then coverage isn't complete until that folder is indexed

  @services
  Scenario: Coverage requires a root and reports the active job
    Given a catalog without a root folder
    When I query index coverage
    Then it fails as root folder not found
    Given a catalog with a queued or interrupted index job
    When I query index coverage
    Then coverage includes the active job and is not complete until the job finishes
