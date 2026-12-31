Feature: Folders and collections share the sidebar
  My folders and my smart collections are both in the sidebar. Each list gets the height that
  it needs, and I can give one of them more. What I open and close in them stays that way, and in
  the Keyword List too.

  Rule: Each list may use what the other leaves free

    @ui
    Scenario Outline: The lists share the height by themselves
      Given <folders> rows of folders and <collections> rows of collections
      When I look at the sidebar, also in the smallest window
      Then <share>

      Examples:
        | folders | collections | share                                                               |
        | 13      | 170         | the collections use all that the folders leave                      |
        | 5,000   | 1           | the folders use all that the collections leave                      |
        | 5,000   | 170         | the folders get 60 percent and the collections 40                   |
        | 13      | 0           | I read that there are no collections, and the folders have the rest |

    @ui
    Scenario: Each list has room for its heading and three rows
      Given one list has many rows and the other has one
      Then the one with a single row still has room for three

    @ui
    Scenario: The rows under the pointer stay
      Given the pointer is over a row
      When I open or close a folder, a count changes, or indexing finds folders
      Then the same row is under the pointer
      And if I was at the collections or the line, the lists only share the height anew once the pointer has left the sidebar

    @ui
    Scenario: The rows stay on the screen
      When the line between the lists moves, by itself or because I drag it
      Then the rows of both lists stay where they are on the screen
      And the line only covers some of them, or shows more
      And what is open or highlighted stays in view if it was
      And at the start and the end of a list, the rows move no further than they have to

    @ui
    Scenario Outline: The line stays while I need it there
      Given the pointer is over the collections or the line above them
      When <I am busy> and indexing finds folders
      Then the line stays where it is, also if the pointer goes elsewhere for that
      And once I am done, it moves only if the pointer is no longer in the sidebar

      Examples:
        | I am busy                     |
        | a menu is open                |
        | a sheet or a question is open |
        | I drag a collection           |
        | I drag the line               |

    @ui
    Scenario Outline: The pointer comes to the collections while I am busy
      Given <I am busy> and the pointer is over the folders
      When it goes to the collections, I am done, and it rests there
      Then the line stays where it is when indexing finds folders

      Examples:
        | I am busy                     |
        | a menu is open                |
        | a sheet or a question is open |

    @ui
    Scenario: Both lists look the same
      Then "Folders" and "Collections" are headings of the same look, also for VoiceOver
      And only the collections can be hidden with their heading
      And what is highlighted is as wide in both lists
      And below the last row of either there is some space
      And the folders still scroll under the window's toolbar, and none of them is covered at the top

  Rule: I can move the line between them

    @ui
    Scenario: Dragging the line
      When I drag the line above the collections up or down
      Then it follows the pointer, as far as each list keeps room for its heading and three rows
      And it stays there when I open folders or save collections
      When I double-click it
      Then the lists share the height by themselves again

    @ui
    Scenario Outline: chidori remembers the place
      Given I dragged the line
      When I <do something>
      Then the line is where I left it

      Examples:
        | do something                          |
        | hide the sidebar and show it again    |
        | hide the collections and show them    |
        | open chidori again                    |

    @ui
    Scenario: A low window moves the line for the time being
      Given I gave the collections much of a tall window
      When the window gets too low for that
      Then the folders still have room for their heading and three rows
      When there is room again
      Then the line is where I left it

    @ui
    Scenario: Without the mouse
      When I choose More Room for Collections or More Room for Folders in View > Panel Sizes
      Then the line moves by one row
      And Share Sidebar Automatically does what a double-click on the line does
      And an item that would change nothing is disabled, as all three are while the collections or the sidebar are hidden
      And VoiceOver reads the line with the height of the collections, and can move it

  Rule: The lists stay as I left them

    @ui
    Scenario Outline: What I opened and closed stays that way
      Given I opened and closed some <entries>
      When I <do this>
      Then the same <entries> are open and closed, also if I had closed everything

      Examples:
        | entries            | do this                                              |
        | folders            | close the window and open it again                   |
        | folders            | quit chidori and open it again, or its next version  |
        | collection folders | hide the list and show it again                      |
        | collection folders | close the window and open it again                   |
        | collection folders | quit chidori and open it again, or its next version  |
        | keywords           | hide the Keyword List and show it again              |
        | keywords           | close the window and open it again                   |
        | keywords           | quit chidori and open it again, or its next version  |

    @ui
    Scenario: The way to my open folder is shown
      Given I closed a folder above the one that is open, and quit
      When I open chidori again
      Then the folders above the open one are open
      And every other folder that I had closed stays closed

    @ui
    Scenario Outline: The first time
      Given <reason>
      When I open chidori
      Then the root folder and the collection folders at the top level are open, and nothing inside them
      And all keywords are closed

      Examples:
        | reason                                                |
        | chidori doesn't remember anything yet                 |
        | a backup has taken the place of the catalog           |
        | what chidori remembers is damaged or far too long     |

    @ui
    Scenario: A folder that isn't there
      Given I opened a folder and it is missing for now
      When it is back, also after I quit chidori and opened it again
      Then it is open
      But a folder, collection folder or keyword that is new is closed

    @ui
    Scenario: A keyword that I delete
      Given I opened a keyword and deleted it
      When I undo that
      Then it is open again

    @ui
    Scenario: Closing a folder with everything inside
      When I hold down Option and click on the triangle of an open folder
      Then it is closed, and so is everything inside when I open it again, also after I quit
      But after a click without Option, what was open inside still is

    @ui
    Scenario: What opens only for a moment isn't remembered
      Given a collection folder opens because I hold something that I drag over it
      When I drop it elsewhere
      Then the collection folder closes again, and is closed the next time
      But if I drop it there, the collection folder stays open

    @ui
    Scenario: A folder that couldn't be listed isn't remembered as open
      When I open a folder and quit before its subfolders were found, or they can't be found
      Then it is closed the next time

    # That nothing is read on the NAS because it was open is in folder-tree.feature.
