Feature: Moving rules in the editor
  I put the rules of a smart collection into another order and into other groups, with the mouse,
  with the keys or with VoiceOver. It is saved with everything else in the sheet.

  Rule: A rule or a group goes where I put it

    @domain @ui
    Scenario Outline: With the keys
      Given a rule is chosen in the list
      When I press <key>
      Then it goes <where>
      And without such a place, nothing happens

      Examples:
        | key | where                                        |
        | ⌥↑  | before the one above it in its group         |
        | ⌥↓  | behind the one below it in its group         |
        | ⌥←  | out of its group, right behind that          |
        | ⌥→  | to the end of the group right above it       |

    @ui
    Scenario: Dragging
      When I drag a rule by the handle at its left
      Then a line shows where it would go, and it goes there when I let go
      And at the end of a group, I choose by going left or right whether it goes into the group or behind it
      And the middle of a closed group stands for the end of that group
      And the list scrolls when I get to its edge

    @ui
    Scenario: Giving up a drag
      When I press Escape while I drag, or let go where the rule can't be, such as outside the list
      Then everything stays, and so does the sheet

    @ui
    Scenario: The rows change while I drag
      When I open or close a group, or add, remove or move something with the keys or VoiceOver
      Then the drag ends, and letting go moves nothing

    @ui
    Scenario: The sheet closes while I drag
      When I save with ⌘Return
      Then the drag ends with the sheet

    @ui
    Scenario: A menu instead of dragging
      When I click the handle, or press Space while it has the keyboard
      Then a menu has the four moves, those that aren't possible in gray, and Remove

    @domain
    Scenario: A group moves with everything in it
      When I move a group
      Then its rules stay in it, in their order

    @domain
    Scenario: The last rule of a group goes
      When I move the only rule of a group to another place
      Then the group is gone, and so is one around it that has no other rule

  Rule: Nothing impossible

    @domain @ui
    Scenario: A group into itself
      Then a group can go neither into itself nor into a group in it

    @domain @ui
    Scenario: Too many levels
      Given a group with groups in it
      When I move it to where there would be more levels than there can be
      Then nothing moves, and with the keys I read why
      And VoiceOver says why each time
      And dragging shows no line there

    @ui
    Scenario: While a save waits
      Given earlier changes are still being saved, and I chose Save
      Then no rule can be moved in any way
      And one that I was dragging stays where it was

  Rule: I don't lose sight of it

    @ui
    Scenario: The moved rule stays chosen
      When I moved a rule
      Then it is still the chosen one and in view, and the list has the keyboard
      And a closed group opens if the rule went into it

    @ui
    Scenario: VoiceOver
      Then each handle is "Move" with the text of its rule, and has an action for each possible move and for Remove
      And so has the list for the chosen rule
      And after a move VoiceOver says the new place, as in "Moved. Rule 2 of 3 in Any of"
      And then how many photos fit, if that can be another number

    @domain @ui
    Scenario: Another order finds the same
      When I move a rule within its group
      Then photos aren't counted again
