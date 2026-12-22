Feature: Add root folder
  A new catalog asks for the single library root folder before indexing.

  @ui
  Scenario: A catalog without a root folder asks for one
    Given a new local catalog
    When the startup shell finishes loading
    Then it shows a quiet empty state asking for the root folder
    And the primary action is Choose Folder...

  @ui
  Scenario: Choosing a folder on a mounted volume adds the root
    Given a folder on a mounted volume is chosen
    When the user confirms adding it as the root folder
    Then the root is stored with the volume identity and relative path
    And the shell shows the root folder and its Not indexed coverage
    And the user can index everything or choose folders to index first
    And no file is copied, moved, renamed or converted

  @ui
  Scenario: Cancelling the folder picker changes nothing
    Given the user cancels the folder picker
    When they return to the empty state
    Then no root folder is added and no error is shown

  @ui
  Scenario: A folder that cannot be used shows the reason and recovery
    Given the selected folder is the volume itself
    When the user tries to add it
    Then the empty state explains that a folder inside the volume is needed

  @ui
  Scenario: An existing root folder is not replaced
    Given the catalog already has a root folder
    When an add-root attempt happens
    Then the existing root stays
    And the shell says that a root folder is already added
