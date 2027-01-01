Feature: Check folders for changes
  When I know that something changed in a folder, I can have that one checked now, with
  everything inside it, instead of waiting until all folders were checked. chidori changes nothing
  on the NAS.

  @services @ui
  Scenario Outline: Only the folders I chose are checked
    Given indexed folders with subfolders, and changes in all of them
    When I choose Check Folder for Changes <where>
    Then the changes in the selected folders and everything inside them are shown
    And no other folder is looked at
    And folders in them that aren't indexed stay as they are

    Examples:
      | where                                                      |
      | in the Library menu, with one folder selected              |
      | in the Library menu, with several folders selected         |
      | in the menu that a right-click on a folder opens           |

  @services
  Scenario: Labels, ratings and keywords follow photos that moved inside the folder
    Given two folders inside another one, with photos that have labels, ratings and keywords
    When I move photos from one to the other, and let two others swap places
    And I check the folder above both
    Then each photo has what I gave it at the end of the check

  @services
  Scenario Outline: A photo that moved into the folder keeps its label
    Given a labeled photo in another folder
    When I move it into the folder, <also>
    And I check only the folder that it is in now
    Then the photo has its label there
    And the other folder shows it no longer

    Examples:
      | also                                         |
      | and nothing else happens                     |
      | and I opened the folder before the check     |

  @services
  Scenario: A photo that moved out of the folder waits for its new folder
    Given a labeled photo in the folder
    When I move it to another folder and check only the old one
    Then it is shown as missing there, and its label is kept with it
    And no other photo gets the label
    When the other folder is checked too, by me or by the daily check
    Then the photo has its label there

  @services
  Scenario: A photo that moved out is recognized if chidori knows its new place already
    Given a labeled photo that I moved to another folder, which was indexed since
    When I check only the old folder
    Then the photo has its label in the new one

  @services
  Scenario: A photo that moved out to the place of a twin is found
    Given a labeled photo, and another one with the same size and modification time in another folder
    When the labeled photo takes the place of the other one
    And I open its old folder, and then check only that
    Then the label is on its photo in the new place

  @services
  Scenario: Photos that nobody has read yet hold up a label
    Given a labeled photo that I moved out of the folder, and a copy of it that is new in the folder
    And more photos of the same size without fingerprints in other folders than are read at once
    When I check only the folder
    Then the label stays with the missing photo, because any of these could be it

  @services
  Scenario: A copy in the folder can get the label of a photo that moved elsewhere
    Given a labeled photo that I moved out of the folder, and one copy of it that is new in the folder
    When I check only the folder
    Then the copy has the label, because it can't be told from a photo that moved inside the folder
    And the message doesn't suggest to check the other folder, because that wouldn't move the label back

  @services
  Scenario Outline: A copy in the folder doesn't take the label of a photo that is back elsewhere
    Given a labeled photo in another folder, which was shown as missing because <what> was away
    And <what> is back in its place, but nothing has looked there since
    When I add a copy of the photo to the folder and check only that
    Then the label is still on the photo in the other folder
    And the message says that there is one new photo, and nothing about the other folder

    Examples:
      | what       |
      | the photo  |
      | its folder |

  @services
  Scenario: Checking a folder reads no more than it needs
    Given a labeled photo that is missing in another folder, and photos that nothing but their contents tells apart from it
    When I check the folder
    Then those photos aren't read for it, because the daily check does that

  @services
  Scenario: Folders that are missing are looked for again
    Given a missing folder inside the folder, which is back on the NAS
    When I check the folder
    Then the missing one is shown again with its photos

  @services
  Scenario: The folder I choose goes first
    Given a check of all folders is running, or photos are being read
    When I check a folder
    Then the other check stops at the next file
    And the folder is checked at once
    And the other check then goes on where it was

  @services @ui
  Scenario Outline: The folder I choose comes next while chidori does something else
    Given <work>
    When I check a folder
    Then the details and the tooltip say that it comes next
    And the check starts once that is done, before every other check

    Examples:
      | work                                 |
      | an index job is running              |
      | a folder I opened is being checked   |

  @services @ui
  Scenario: There is one check of chosen folders at a time
    Given a folder is being checked
    Then Check Folder for Changes and Check for Changes are off
    And a tooltip in the folder's menu says which folder is being checked
    And no check and no index job starts by itself

  @services
  Scenario Outline: Checking a folder makes way like any check
    Given a folder is being checked
    When <interruption>
    Then the check waits until that is done, and goes on with what is left

    Examples:
      | interruption            |
      | I open a folder         |
      | I start an index job    |

  @services @ui
  Scenario: I can stop the check of a folder
    Given a check of all folders that made way for the check of a folder
    When I choose Stop Checking
    Then only the check of the folder ends, and no folder changes its state
    And the other check goes on
    And the daily check is due when it was

  @services @ui
  Scenario Outline: Stop Checking never ends another check than the one that the window shows
    Given the window shows <shown> with Stop Checking
    When that check gives way to <other> in the moment in which I choose Stop Checking
    Then <other> goes on

    Examples:
      | shown                         | other                         |
      | the check of a folder         | the daily check               |
      | the daily check               | the check of a folder         |

  @services @ui
  Scenario: The NAS goes away while a folder is checked
    When the NAS goes away while I check a folder
    Then a message says so, and nothing is shown as missing because of that
    And minutes after the NAS is back, the check goes on with the folders that are left

  @services
  Scenario: Quitting ends the check of a folder
    When I quit chidori while a folder is checked
    Then no folder changes its state, and what was found is kept
    And the next daily check looks at the rest

  @services
  Scenario: Checking a folder doesn't replace the daily check
    Given a daily check is due
    When I check a folder
    Then the daily check is still due
    And photos that went missing are still looked for in all folders

  @services @ui
  Scenario Outline: The window says what the check found
    Given <what happened> in the folder "Italy"
    When I check it
    Then a message says "<message>", and VoiceOver reads it

    Examples:
      | what happened                                   | message                                                                                               |
      | three new photos and a deleted one              | Checked “Italy”: 3 new photos, 1 missing. If photos were moved to another folder, check that one too. |
      | a photo that has moved to a subfolder           | Checked “Italy”: 1 moved photo.                                                                       |
      | nothing                                         | Checked “Italy”: no changes.                                                                          |
      | the folder itself is gone, with photos in it    | “Italy” is missing. If photos were moved to another folder, check that one too.                       |
      | the folder itself is gone, and it was empty     | “Italy” is missing.                                                                                   |
      | a folder in it has another name                 | Checked “Italy”: 1 renamed folder.                                                                    |
      | a folder that can't be read                     | “Italy” couldn't be read.                                                                             |
      | a subfolder “Rome” that can't be read           | Checked “Italy”: no changes. “Rome” couldn't be read.                                                 |

  @services @ui
  Scenario Outline: The message doesn't hide what wasn't checked
    When I check a folder and <situation>
    Then the message says so

    Examples:
      | situation                                                |
      | photos are missing that may be in another folder         |
      | a folder inside it can't be read                         |
      | a folder inside it waits for a paused index job          |

  @ui
  Scenario Outline: Checking a folder is offered where it can find something
    When I right-click <folder>
    Then the menu <offer>

    Examples:
      | folder                                       | offer                                              |
      | an indexed folder                            | has Check Folder for Changes                       |
      | a folder with an indexed one inside it       | has Check Folder for Changes                       |
      | a missing folder                             | has Check Folder for Changes                       |
      | a folder in which nothing is indexed         | doesn't have it                                    |
      | the root folder                              | has it, and it is the same as Check for Changes    |

  @ui
  Scenario: The volume is away
    Given the volume isn't mounted
    Then Check Folder for Changes is gray, and its tooltip in the folder's menu says why
