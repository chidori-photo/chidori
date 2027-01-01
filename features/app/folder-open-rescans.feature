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
  Scenario: Opening a folder while the volume is gone
    Given an indexed folder whose volume becomes unavailable
    When I open the folder
    Then I see its photos, and the folder is still shown as indexed
    And a message says that the volume is unavailable
    And no indexing error is reported

  @ui
  Scenario Outline: A folder I opened during an outage is checked once the NAS is back
    Given <outage>
    And a photo was added to a folder outside chidori
    When I open the folder
    Then the new photo isn't there yet
    When the NAS is back and I do nothing
    Then the new photo appears, and the message about the outage is gone
    And my selection stays, and photos that are damaged aren't read again

    Examples:
      | outage                                         |
      | the volume is gone, and I see that             |
      | the volume is gone, but chidori hasn't seen it |
      | the NAS doesn't answer, but stays mounted      |

  @ui
  Scenario: Only the open folder is checked after an outage
    Given I opened one folder after the other during an outage
    When the NAS is back and I do nothing
    Then the open folder is checked, and the others are when I open them

  @ui
  Scenario: Opening a folder that may have changed
    Given a folder is shown as stale, because it couldn't be read once
    When I open it
    Then it is checked at once and shown as indexed

  @ui
  Scenario: Opening a folder that an index job couldn't read
    Given a folder that was indexed before is shown as failed
    When I open it
    Then I see its photos and why it couldn't be read, but it isn't read again
    And it is tried again by the scheduled rescans and Try Failed Folders Again

  @ui
  Scenario Outline: The check after an outage doesn't repeat the message about it
    Given a message says that the NAS disconnected while I opened a folder
    And I <did> it
    When the folder is checked by itself, and the NAS disconnects again
    Then the message <result>
    But if I open the folder again and that fails, a message says so

    Examples:
      | did            | result                                 |
      | dismissed      | doesn't come back                      |
      | didn't dismiss | stays, and VoiceOver doesn't repeat it |

  @ui
  Scenario: Opening a folder that a paused job still has to read
    Given indexing is paused, and a folder waits to be indexed again
    When I open the folder
    Then it isn't checked, and the job reads it later

  @ui
  Scenario Outline: An interrupted folder-open rescan shows the folder's current state
    Given an indexed folder with cataloged items
    When <interruption>
    Then the folder list and the folder contents show the folder as <state>
    And no rescan error is reported

    Examples:
      | interruption                                   | state              |
      | its folder-open rescan is cancelled            | indexed            |
      | I queued it for indexing before it was checked | waiting to be read |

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
  Scenario: Opening another folder before the one shown at launch is checked
    Given chidori has just opened and hasn't checked the folder it shows yet
    When I open another folder
    Then that folder is checked once
    And no other folder is

  @ui
  Scenario Outline: Another folder doesn't open before the one shown at launch is checked
    Given chidori has just opened and hasn't checked the folder it shows yet
    When I open another folder, but <it doesn't open>
    Then the folder from before is shown again
    And it is checked

    Examples:
      | it doesn't open  |
      | it can't be read |
      | I cancel that    |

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
    Then the new photos in it appear while that check is still running

  @ui
  Scenario Outline: The volume isn't there when the first folder is to be checked
    Given the volume <isn't there>
    When I open chidori
    Then the first folder appears and isn't checked
    And no folder becomes stale, and there is no rescan error
    When the volume is back and I do nothing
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
