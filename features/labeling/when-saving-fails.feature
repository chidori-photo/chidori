Feature: When a label, rating or keyword can't be saved
  The catalog is the only place for my labels, ratings and keywords. If chidori can't save a
  change, it says why, so that I know whether trying again helps.

  @persistence @ui
  Scenario Outline: The Mac's disk is full
    Given the Mac's disk is full
    When I <change>
    Then nothing has changed
    And I read that there isn't enough space on this Mac, and that I can try again after freeing some
    When I free some space and do it again
    Then it is saved

    Examples:
      | change                              |
      | set the color label of photos       |
      | rate photos                         |
      | add a keyword to photos             |
      | remove a keyword from photos        |
      | rename, move or delete a keyword    |
      | undo or redo such a change          |
      | set the color label of a folder     |
      | give a color label a name of my own |

  @persistence
  Scenario: Something else is in the way
    Given SQLite can't save a change for a reason that can pass, such as a locked file
    Then chidori doesn't say that the Mac's disk is full
