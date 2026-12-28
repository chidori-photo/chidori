Feature: Folders and collections share the sidebar
  My folders and my smart collections are both in the sidebar. Each list gets the height that
  it needs, and I can give one of them more.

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
      When I choose More Room for Collections or More Room for Folders in the View menu
      Then the line moves by one row
      And Share Sidebar Automatically does what a double-click on the line does
      And an item that would change nothing is disabled, as all three are while the collections or the sidebar are hidden
      And VoiceOver reads the line with the height of the collections, and can move it
