Feature: Browse partial indexed results
  Indexed results stay browsable while indexing continues. Unindexed and stale
  folders are visibly labeled and never masquerade as empty folders.

  @ui
  Scenario: Displays the whole root folder and an unindexed folder state
    Given a catalog with a root folder that is not indexed yet
    When the library workspace opens
    Then the root folder is selected
    And it is shown as Not indexed with an action to index it
    And its contents are not shown as an empty indexed folder

  @ui
  Scenario: Shows discovered folders and indexes one of them later
    Given a root folder with a discovered Not indexed folder "Photos"
    When the user opens "Photos" and chooses Index Folder
    Then "Photos" is queued and indexed without indexing the rest of the root
    And its indexed items are shown when indexing finishes

  @ui
  Scenario: Partial results are shown while indexing continues
    Given one folder is already indexed with items and another folder is still indexing
    When the user views the indexed folder
    Then its items remain visible while the job runs
    And the other folder is labeled Indexing
    And coverage stays marked as partial until the job finishes

  @ui
  Scenario: A stale folder keeps its items but explains they may be out of date
    Given an indexed folder became stale when indexing was paused
    When the user views that folder
    Then it says that it may have changed
    And its cataloged items remain visible
    And an action offers to index the folder again

  @ui
  Scenario: Folder list is ordered parent first
    Given folders "Photos", "Photos/2024" and "Zebras" under the root
    When the folder list is built
    Then the list is root first, then children alphabetically, with nested folders indented under their parent

  @ui
  Scenario: Folder tree keeps branches and selection across coverage refresh
    Given folders "Photos", "Photos/2024" and "Zebras" under the root
    When the user expands "Photos" and selects "Photos/2024"
    And coverage refreshes and the folder rows are replaced
    Then the tree keeps "Photos" expanded and "Photos/2024" selected

  @ui
  Scenario: Folder tree follows changes while the user browses
    Given the folder tree shows folders "Photos" and "Zebras" under the root
    When the user selects "Photos"
    Then "Photos" is selected and the rest of the tree stays as it is
    And a changed color label, index state or new folder appears in the tree

  @ui
  Scenario: Folder tree stays where I left it while indexing finds more
    Given indexing is running and I expanded some folders, selected one and scrolled
    When folders change their index state or new folders are found
    Then the tree shows them
    And the folders I expanded stay expanded, also inside a folder I collapsed since
    And my selection stays, and the folders I was looking at don't move

  @ui
  Scenario: Progress stays current while the folder tree catches up
    Given indexing is running in a large library
    When more folders are indexed or found
    Then the folder counts follow right away
    And the folder I opened shows its own state right away
    And the folder tree follows a few seconds later, at the latest when indexing ends
