Feature: Explore folders before they are indexed
  The folder tree shows every folder of the library, not only the indexed ones.
  Expanding a folder looks for its subfolders on the NAS. That reads no photos
  and never waits for indexing. Every folder has the same symbol before its name. A mark
  near the end of the row shows what is left to do in the folder and everything known
  inside it, and where indexing is now. A folder that is done has none.

  @services
  Scenario: Expanding a folder finds its subfolders
    Given a folder that isn't indexed, with subfolders, photos and hidden folders on the NAS
    When I expand it
    Then I see its subfolders as Not indexed, but not the hidden ones
    And nothing inside the subfolders was read
    And no photo is in the catalog

  @ui
  Scenario: Explore the whole library without indexing
    Given I just added the root folder
    When I expand the root folder and then a folder inside it
    Then I see the folders inside both
    And nothing is indexed

  @ui
  Scenario: The root folder opens when its first subfolders are found
    Given I just added the root folder and none of its subfolders are known
    When indexing finds the first ones
    Then the root folder opens by itself and I see them
    When I close it and indexing finds more
    Then it stays closed

  @ui
  Scenario: The root folder stays closed if I closed it before anything was found
    Given I expanded the root folder and closed it again while the NAS was slow
    When indexing finds its first subfolders
    Then it stays closed

  @ui
  Scenario: The root folder also opens after it couldn't be listed
    Given I expanded the root folder, but it couldn't be listed
    When indexing finds its first subfolders
    Then the root folder opens by itself and I see them

  @ui
  Scenario: Any other folder stays closed after it couldn't be listed
    Given I expanded a folder inside the root folder, but it couldn't be listed
    And the folder tree changed while the NAS was slow
    When indexing finds its first subfolders
    Then it stays closed

  @ui
  Scenario: Known folders are there at once
    Given I expanded a folder earlier
    When I open chidori again and expand the folder
    Then I see its known subfolders at once
    And new ones on the NAS appear a moment later

  @services
  Scenario: Expanding a folder again finds what changed
    Given a folder that isn't indexed, whose subfolders I have seen
    When a subfolder is added, renamed in case only, deleted or brought back on the NAS
    And I expand the folder again
    Then I see the change
    And folders I indexed stay indexed and keep their color labels

  @ui
  Scenario: The triangle shows whether there can be something inside
    Given a folder that was never listed
    Then I can expand it
    When I expand it and it has no subfolders
    Then its triangle goes away
    When a subfolder is added to it on the NAS and I expand the folder above it again
    Then I can expand it again and see the new subfolder

  @ui
  Scenario: Only expanding a folder myself reads it
    Given folders that I expanded in the last session, or that are around the open folder
    When chidori shows them expanded again
    Then none of them is read
    When I collapse one and expand it again
    Then only that one is read

  @ui
  Scenario: A slow folder doesn't hold me up
    Given I expanded a folder and the NAS doesn't answer
    Then its row says that it is loading
    And I can open other folders, expand them, or collapse this one
    When I collapse it and expand it again
    Then it is still read only once

  @services
  Scenario Outline: A folder that can't be listed changes nothing
    Given a folder with known subfolders
    When I expand it and <problem>
    Then I'm told in plain words what went wrong
    And everything in the catalog stays as it was
    When the problem is solved and I expand the folder again
    Then I see its subfolders

    Examples:
      | problem                            |
      | the volume isn't mounted           |
      | the volume disconnects             |
      | the NAS doesn't answer in time     |
      | I have no permission for it        |
      | the folder is no longer there      |

  @services
  Scenario Outline: Expanding a folder never disturbs other work
    Given <work> is running
    When I expand a folder
    Then I see its subfolders before that work is done
    And the work carries on and ends as it would have

    Examples:
      | work                 |
      | indexing             |
      | checking for changes |

  @services
  Scenario: Indexing takes over what I found
    Given indexing is running
    When I expand a folder that it hasn't reached yet
    Then the subfolders I see are indexed too

  @services
  Scenario: Folders deleted during indexing are left to it
    Given indexing is running and a subfolder is deleted on the NAS
    When I expand the folder above it
    Then the subfolder isn't marked as missing by that
    When I expand it again after indexing
    Then it is

  @ui
  Scenario: Looking for deleted folders doesn't hold me up
    Given a folder whose subfolders I have seen, one of which is deleted on the NAS
    When I expand the folder again
    Then its row stops saying that it is loading as soon as I see its subfolders
    And the deleted one goes away a moment later

  @services
  Scenario: A folder that was found to be deleted doesn't come back
    Given I expand a folder while the NAS is slow
    When a subfolder is deleted and indexing notices it before I see the result
    Then the subfolder stays missing

  @services
  Scenario: A folder renamed while it was being listed doesn't come back under its old name
    Given I expand a folder while the NAS is slow, and it has said what is in it
    When a subfolder is renamed on the NAS and a check notices it before I see the result
    Then I see the subfolder under its new name only, with its color label

  @services
  Scenario: A folder renamed and renamed back while it was being listed doesn't appear twice
    Given I expand a folder while the NAS is slow, and it has said what is in it
    When checks notice that a subfolder got another name and then its old one again
    Then I see the subfolder once, under its old name

  @services
  Scenario: Opening a folder while it is being listed doesn't bring back what is gone
    Given I expand a folder while the NAS is slow, and it has said what is in it
    When a subfolder is deleted or gets its old name back on the NAS, and I open the folder before I see the result
    Then I see only the subfolders that the folder has now

  @ui
  Scenario: A folder that a check indexes while I expand it shows what the check found
    Given I expand a folder while the NAS is slow
    When a check finds a new subfolder in it, and is still under way when the folder has been listed
    Then I see the new subfolder without waiting for the check
    And I see what the check finds later, too

  @ui
  Scenario: A folder that turns out to have no subfolders while I expand it can't be expanded
    Given I expand a folder while the NAS is slow
    When an index job finds no subfolders in it before the folder has been listed
    Then the folder isn't shown as expanded with nothing in it

  @services
  Scenario: A folder renamed after it was listed isn't marked as missing
    Given I expand a folder while one of its subfolders is somewhere else
    When the subfolder is back under a new name and a check notices it before chidori looks it up
    Then the subfolder isn't missing

  @services
  Scenario: A folder that is deleted while it is being listed is left to the check
    Given I expand a folder while the NAS is slow, and it has said what is in it
    When the folder is deleted and a check notices it before I see the result
    Then the folder stays missing
    And I'm not told that something went wrong

  @services @ui
  Scenario: A folder that changes each time it is listed can be expanded again
    Given a folder whose subfolders change each time chidori lists it
    When I expand it
    Then chidori lists it three times, and then tells me to expand it again
    And nothing is added from what it listed

  @services
  Scenario: A subfolder doesn't come back without the folder it is in
    Given I expand a folder, and a deleted subfolder of it is back
    When chidori notices that the folder itself was deleted, before it has looked up the subfolder
    And both are on the NAS again
    Then the subfolder stays missing as long as the folder is
    When I expand the folder above them, and then the folder
    Then both are back

  @persistence
  Scenario: New folders inside a chosen folder are chosen too
    Given a folder I chose to index
    When expanding it finds a new subfolder
    Then the subfolder is chosen too
    And it waits until chidori next looks for new folders to index

  @services
  Scenario: Choosing folders works while another one is being listed
    Given I choose to index a folder
    When expanding it finds a new subfolder at the same moment
    Then the folder and the new subfolder are indexed

  @ui
  Scenario: A folder with many photos can be expanded
    Given a folder with 10,000 photos and one subfolder
    When I expand it
    Then I see only the subfolder, and no photo is in the catalog

  @domain
  Scenario Outline: A folder's mark covers everything known inside it
    Given a folder where <inside>
    When I look at the folder tree
    Then the folder has <mark> and is read out as <words>

    Examples:
      | inside                                                    | mark                | words            |
      | nothing is indexed                                        | an empty circle     | Not indexed      |
      | the folder is indexed, but a folder deep inside is not    | a half circle       | Partly indexed   |
      | only a folder deep inside is indexed                      | a half circle       | Partly indexed   |
      | I paused or abandoned indexing halfway                    | a half circle       | Partly indexed   |
      | a folder deep inside is being read now                    | arrows in a circle  | Indexing         |
      | the folder and everything known inside are indexed        | no mark             | Indexed          |

  @domain
  Scenario Outline: A folder that indexing hasn't reached yet waits
    Given indexing is running or queued and will read everything that is left in a folder
    But it isn't reading anything in that folder now
    When <inside>
    Then the folder has <mark> and is read out as <words>

    Examples:
      | inside                                         | mark            | words                               |
      | nothing is indexed                             | an empty circle | Waiting to be indexed               |
      | some of it is indexed                          | a half circle   | Partly indexed, the rest is waiting |
      | all of it is indexed and is being indexed again | no mark         | Indexed, waiting to be indexed again |

  @domain
  Scenario: A folder waits only if indexing will finish it
    Given I chose one of two folders inside a folder that isn't indexed
    When indexing is queued
    Then the chosen folder is read out as Waiting to be indexed
    And the folder above it as Not indexed

  @domain
  Scenario: A folder that I find in a waiting one waits too
    Given indexing is running and hasn't reached a folder yet
    When I expand that folder and see its subfolders for the first time
    Then it and its subfolders are read out as Waiting to be indexed
    But not a subfolder that this job leaves out

  # The tree doesn't know whether a folder has photos. One that was half read when
  # indexing was paused is Partly indexed until I resume, and then waits with an empty
  # circle until it is read again.

  @ui
  Scenario: The marks follow while indexing runs
    Given I opened some folders in the tree, selected one and scrolled
    When indexing reads one folder after the other
    Then only the folder being read and those above it are marked as Indexing
    And a folder changes from waiting to Indexing to Indexed without a click
    And those above it are Indexed as soon as everything in them is
    And my selection, the folders I opened and the place I scrolled to stay

  @ui
  Scenario: A folder that is done never looks as if it still waited
    Given indexing is running in a large library, where the tree follows a few seconds later
    When a folder is done and the next one is read
    Then the first is marked as Indexing until the tree shows it as Indexed

  @ui
  Scenario: No folder is marked as Indexing after a pause
    Given indexing is reading a folder
    When I pause it
    Then nothing in the tree says Indexing

  @ui
  Scenario: An open folder says whether it is being read or waits
    Given indexing is running and I opened a folder that it hasn't reached
    Then the window says that the folder is waiting to be indexed
    When indexing reads it
    Then the window says so right away

  @domain
  Scenario Outline: A folder that needs a look has a mark of its own
    Given an indexed library where one folder <problem>
    When I look at the folder tree
    Then that folder has <mark> and is read out as <words>
    And the folders above it don't get that mark

    Examples:
      | problem           | mark              | words             |
      | can't be read     | a triangle        | Couldn't be read  |
      | may have changed  | a dashed circle   | May have changed  |
      | is missing        | a triangle        | Missing           |

  @ui
  Scenario: A problem stands out, and the names stay in place
    Given a folder tree with folders that are done, unfinished and missing
    When I look at the rows
    Then every name follows the same folder symbol, at the same distance
    And the triangle is as dark as the names, also in the selected row
    When a folder is done
    Then its mark goes away, and its name stays where it is

  @domain
  Scenario: Missing folders don't count
    Given an indexed folder with a missing folder inside it
    When I look at the folder tree
    Then the folder has no mark and is read out as Indexed

  @ui
  Scenario: Marks are explained in words
    Given the folder tree with its marks
    Then the rows show only the symbols, and the dots of color labels
    When I point at a row, listen to it with VoiceOver or open the folder
    Then I learn its state in words, also that a folder without a mark is indexed

  @ui
  Scenario: VoiceOver reads a folder
    Given folders with different marks, some with a color label
    When I go through the folder tree with VoiceOver
    Then I hear each folder once, with its name, its number, what its mark means and its color label
    And I don't hear the symbols

  @ui
  Scenario: Rows fit the sidebar
    Given the sidebar is as wide as when chidori opens
    And a folder six levels below the root folder has a mark, a long name and a color label
    When I look at its row
    Then I see its mark, the dot of its color label and enough of its name
    And I don't have to scroll sideways

  @ui
  Scenario: The tree says where indexing is without moving
    Given a folder is being indexed
    Then its mark is a symbol of its own that doesn't move
    And its tooltip and VoiceOver say Indexing

  @ui
  Scenario: The open folder's state never lags behind
    Given indexing is running in a large library, where the tree follows a few seconds later
    When the folder I opened has been indexed
    Then the window no longer says that the folder is being indexed

  @ui
  Scenario Outline: Index a folder from the tree
    Given a folder that isn't indexed, with folders inside it
    When I select it in the folder tree and choose Index Folder <where>
    Then it and everything inside it are indexed, and nothing else

    Examples:
      | where                                                |
      | in the menu that a right-click on the row opens      |
      | in the Library menu                                  |
      | with the keyboard shortcut                           |
      | in the toolbar                                       |

  @ui
  Scenario: Index several folders at once
    Given I selected three folders in the tree
    When I choose Index 3 Folders
    Then all three are indexed in one go, which I can pause, resume or abandon as one

  @ui
  Scenario: The open folder stays while I select others
    Given a folder is open
    When I add other folders to the selection
    Then the grid still shows the open folder
    When I take the open folder out of the selection
    Then the topmost folder that is still selected opens
    When I collapse a folder that hides the open one
    Then the grid still shows it

  @ui
  Scenario: A right-click on another row is about that row
    Given I selected two folders in the tree
    When I right-click a folder that isn't selected
    Then the menu is only about that folder, and my selection stays
    When I right-click one of the selected folders
    Then the menu is about both

  @ui
  Scenario Outline: Index Folder does what is left to do
    Given a selected folder where <inside>
    Then the Library menu offers <title>
    And choosing it reads <what>

    Examples:
      | inside                                         | title          | what                            |
      | nothing is indexed                             | Index Folder   | everything inside               |
      | some folders are indexed and others are not    | Index Folder   | only the folders that are left  |
      | everything is indexed                          | Reindex Folder | everything inside again         |

  @ui
  Scenario Outline: A right-click offers Index Folder only if something is left to do
    Given a folder where <inside>
    When I right-click it
    Then the menu <has it>

    Examples:
      | inside                                         | has it                                                    |
      | nothing is indexed                             | starts with Index Folder                                  |
      | a folder may have changed                      | starts with Index Folder                                  |
      | everything is indexed                          | doesn't have it, and Reindex Folder is in the Library menu |

  @ui
  Scenario: Index Folder is off for a moment
    Given indexing is running
    When I right-click a folder that isn't indexed
    Then Index Folder is gray, and its tooltip says why

  @ui
  Scenario: Indexing the root folder from the tree asks first
    Given the root folder is selected
    When I choose Index Folder…
    Then I'm told that it can take a day or more
    And nothing is indexed until I confirm

  @ui
  Scenario: A missing folder can't be indexed
    Given a missing folder is selected
    Then Index Folder is disabled in the Library menu
    And a right-click on the folder doesn't offer it

  @ui
  Scenario Outline: Reveal a folder in Finder
    Given a folder in the tree, indexed or not
    When I choose <item>
    Then Finder shows the folder

    Examples:
      | item                                                         |
      | Reveal in Finder in the menu that a right-click on it opens  |
      | Reveal Folder in Finder in the Library menu                  |

  @ui
  Scenario Outline: Only one folder that is there can be revealed
    Given I selected <folders>
    Then a right-click on them doesn't offer Reveal in Finder
    And Reveal Folder in Finder is disabled in the Library menu

    Examples:
      | folders          |
      | a missing folder |
      | two folders      |

  @services @ui
  Scenario Outline: A folder that can't be found isn't revealed
    When I choose Reveal in Finder for a folder and <problem>
    Then Finder isn't asked
    And I read <message>, with the name of the folder

    Examples:
      | problem                                              | message                                    |
      | the NAS doesn't answer when chidori looks for it     | the same as for a photo                    |
      | the volume isn't mounted                             | the same as for a photo                    |
      | the folder is no longer on the NAS                   | that the folder is no longer where it was  |

  @ui
  Scenario Outline: Revealing a folder ends when I go on
    Given Reveal in Finder for a folder waits for the NAS
    When I <go on>
    Then the folder isn't shown later, and I see no error about it
    And I can choose Reveal in Finder again at once

    Examples:
      | go on                |
      | open another folder  |
      | select another photo |

  @ui
  Scenario: A filter doesn't end revealing a folder
    Given Reveal in Finder for a folder waits for the NAS
    When I set a filter that hides the active photo
    Then the folder is still shown once the NAS answers

  @ui
  Scenario: Command-R is about the photo, also in the folder tree
    Given a photo and a folder are selected, and the folder tree has the keyboard
    When I press Command-R
    Then Finder shows the photo, as from anywhere else in the window
