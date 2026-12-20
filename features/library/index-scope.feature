Feature: Add root folder and choose an index scope
  Originals stay on the NAS and are never copied or moved. Indexing can start
  with chosen folders so a large library does not block first use.

  @ui
  Scenario: Adding a root folder offers an index scope
    Given a catalog with no root folder
    When I add the NAS root folder in place
    Then the catalog has one root folder
    And I can choose to index everything or select folders to index first
    And no file is copied, moved, renamed or converted

  @domain
  Scenario: Only selected folders are indexed
    Given a root folder with folders "Photos" and "Videos" that are not indexed
    When I choose to index "Photos"
    Then "Photos" is indexed
    And "Videos" remains not indexed
    And the catalog reports partial coverage

  @domain
  Scenario: Opening a not indexed folder does not start indexing
    Given a folder is not indexed
    When I open that folder
    Then I see that it is not indexed and an action to index it
    And no indexing starts until I choose that action

  @domain
  Scenario: Remaining folders can be indexed later
    Given a catalog with only "Photos" indexed and "Videos" not indexed
    When I choose to index the remaining folders
    Then "Videos" becomes indexed
    And the catalog no longer reports partial coverage
