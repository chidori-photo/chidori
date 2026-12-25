Feature: Rescan a folder when it is opened
  Opening an indexed folder checks it for external changes without hashing,
  and refreshes only what changed. The folder shown at launch is checked like one that I open.

  @ui
  Scenario: Opening an indexed folder refreshes external changes without hashing
    Given an indexed folder with cataloged items
    And a new file appears on disk outside chidori
    When I open the folder
    Then the new file appears in the folder contents
    And the quick content hasher is not called
    And the filesystem work does not run on the main thread

  @ui
  Scenario: The rescan of an unchanged folder doesn't disturb me
    Given an indexed folder with cataloged items
    And nothing changed on disk
    When I open the folder
    Then my selection, scroll position and loaded thumbnails stay as they are when the rescan ends
    And thumbnails that failed earlier can load again

  @ui
  Scenario: Item changes appear in the open folder
    Given an indexed folder with cataloged items
    And a file is added, changed, removed or restored outside chidori
    When I open the folder
    Then its contents show the change
    And the folder tree stays as it is

  @ui
  Scenario: A new subfolder appears in the folder tree
    Given an indexed folder with cataloged items
    And a new subfolder appears on disk outside chidori
    When I open the folder
    Then the new subfolder appears in the folder tree and is indexed
    And the coverage counts the new subfolder
    And my selection, scroll position and loaded thumbnails stay as they are

  @ui
  Scenario: A new subfolder appears even if I change the sort order during the refresh
    Given an indexed folder with a new subfolder on disk
    When I open the folder and change its sort order before the refresh ends
    Then the new subfolder appears in the folder tree

  @ui
  Scenario: Changes in a folder I left don't disturb the open folder
    Given an indexed folder whose rescan is still running
    When I open another folder
    And the first rescan finds a new file
    Then the other folder stays open with its selection, scroll position and loaded thumbnails
    And the new file appears when I open the first folder again

  @ui
  Scenario: Reopening a folder during its rescan keeps the rescanned contents
    Given an indexed folder whose rescan is still running
    When I open the same folder again
    And the rescan finds a new file before the folder's items finish loading
    Then the new file stays in the folder contents

  @ui
  Scenario: A color label set while a folder reopens stays visible
    Given an open indexed folder with no changes on disk
    When I open the same folder again
    And I give the folder a color label before its items finish loading
    Then the folder tree keeps showing the color label

  @ui
  Scenario: Opening an unindexed folder does not rescan it
    Given a not-indexed folder
    When I open the folder
    Then it remains not indexed
    And the filesystem is not listed for that folder

  @ui
  Scenario: A failed folder-open rescan marks the folder stale and reports the rescan error
    Given an indexed folder whose volume becomes unavailable
    When I open the folder
    Then the folder becomes stale with its cataloged items kept
    And the rescan error explains the volume is unavailable
    And no indexing error is reported

  @ui
  Scenario: An interrupted folder-open rescan shows the folder's current state
    Given an indexed folder with cataloged items
    When its folder-open rescan is cancelled or the folder's index state changed meanwhile
    Then the folder list and the folder contents show the folder as stale
    And no rescan error is reported

  @ui
  Scenario Outline: A photo added while chidori was closed appears after launch
    Given chidori <place>
    And a new photo was added to the folder it will show, while chidori was closed
    When I open chidori
    Then the folder appears without waiting until it is checked
    And the new photo appears soon after
    And my selection and scroll position stay as they are
    And the folder is checked once

    Examples:
      | place                                                |
      | remembers a folder with a photo selected             |
      | remembers no place, so that it shows the root folder |

  @ui
  Scenario: The folder shown at launch includes the photos of its subfolders
    Given the folder that chidori will show includes the photos of its subfolders
    When I open chidori
    Then the folder itself is checked, as when I open it
    And its subfolders aren't

  @ui
  Scenario: Opening the folder that is being checked at launch
    Given chidori has just opened and checks the folder it shows
    When I open that folder again
    Then it isn't checked a second time
    But if I open it later, it is checked again

  @ui
  Scenario Outline: Opening a folder before the one shown at launch is checked
    Given chidori has just opened and hasn't checked the folder it shows yet
    When I open <folder>
    Then <folder> is checked once
    And no other folder is

    Examples:
      | folder         |
      | that folder    |
      | another folder |

  @ui
  Scenario: Choosing another sort order while the first folder loads
    Given chidori has just opened and the first folder still loads
    When I choose another sort order
    Then the folder is checked once

  @ui
  Scenario: A check of all folders is running when the first folder appears
    Given the first folder couldn't be read when chidori opened
    And a check of all folders is running
    When the first folder can be read
    Then that check covers the folder, and it isn't checked a second time
    But if the check ends before it reached the folder, the folder is checked then

  @ui
  Scenario Outline: The volume isn't there when the first folder is to be checked
    Given the volume <isn't there>
    When I open chidori
    Then the first folder appears and isn't checked
    And no folder becomes stale, and there is no rescan error
    When the volume is back and I open the folder again
    Then it is checked

    Examples:
      | isn't there                              |
      | isn't mounted when I open chidori        |
      | goes away while the first folder appears |

  @ui
  Scenario: Closing the window while the folder shown at launch is checked
    Given chidori has just opened and checks the folder it shows
    When I close the window
    Then the check goes on and the folder doesn't become stale
