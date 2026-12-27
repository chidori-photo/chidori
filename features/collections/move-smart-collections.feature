Feature: Moving smart collections
  I put my smart collections in order: into collection folders, or at the top level. No photo and no
  rule changes by it.

  Rule: I can move with the menus, by dragging or in the editor

    @ui
    Scenario Outline: Another place
      Given a smart collection "Italy" and a collection folder "Europe", both at the top level
      When I move <this> into the collection folder "Trips" <way>
      Then it is in "Trips", with everything in it, highlighted and in view
      And VoiceOver says where it is now

      Examples:
        | this     | way                                                               |
        | "Italy"  | with Move to in its context menu                                  |
        | "Europe" | with Move to in its context menu                                  |
        | "Italy"  | with Move Smart Collection to in the Library menu                 |
        | "Europe" | with Move Collection Folder to in the Library menu                |
        | "Italy"  | by dragging it onto "Trips" or something in it                    |
        | "Europe" | by dragging it onto "Trips" or something in it                    |

    @ui
    Scenario: The places in the menu
      Then the menu has the top level and all collection folders, each with the ones it is in
      And the place where it is now has a check mark and is gray
      And a folder doesn't have itself and the folders inside it there
      And without any collection folder, the item is gray and says that I need one first

    @ui
    Scenario: To the top level by dragging
      When I drag something onto a smart collection at the top level, or between two rows there
      Then it goes to the top level

    @ui
    Scenario: Where nothing can be dropped
      When I drag something to where it is, or a folder onto itself or something inside it
      Then the list doesn't take it

    @services @ui
    Scenario: Another place, name and rules at once
      Given "Trips" has another "Italy"
      When I edit "Italy", choose "Trips" and the name "Rome", and save
      Then "Rome" is in "Trips" with its new rules
      And whether a name is taken depends on the chosen place
      But if one of them is refused, nothing has changed

    @ui
    Scenario: New rules after a move
      Given I moved "Italy" into "Trips", and that still waits for an earlier change
      When I open the editor of "Italy", change its rules and save
      Then "Italy" is in "Trips" with its new rules
      But if I chose another place in the editor, it is there

  Rule: Everything stays about the same smart collection

    @ui
    Scenario Outline: The open smart collection stays open
      Given a smart collection in "Europe" is open, and a photo is selected
      When I move <this> into "Trips"
      Then its photos stay in their order, and the same photo is selected
      And the details say where it is now

      Examples:
        | this                 |
        | the smart collection |
        | "Europe"             |

  Rule: A move that isn't possible is refused with the reason

    @ui
    Scenario: The name is taken there
      Given "Trips" has a smart collection "ITALY"
      When I move "Italy" into "Trips"
      Then it stays where it is, and a message says that there is already one with this name in "Trips"

    @ui
    Scenario: Something is gone
      When I move something, and it or its new place is gone by then
      Then nothing else changes, and a message says what was deleted

    @ui
    Scenario: Quitting right after moving
      When I move something and quit at once
      Then chidori quits once it is moved, or stays open if that was refused
