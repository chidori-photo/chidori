Feature: Duplicating a smart collection
  I make a copy of a smart collection to change its rules without losing the old ones.

  @ui
  Scenario: A copy
    Given a smart collection "Italy" in "Trips"
    When I choose Duplicate in its context menu, or Duplicate Smart Collection in the Library menu
    Then "Italy copy" is in "Trips" too, with the same rules, and in view
    And VoiceOver says both names and where the copy is
    And the photos and my selection stay

  @domain
  Scenario Outline: The name of the copy
    Given "Trips" has the smart collections or collection folders <these>
    When I duplicate <one>
    Then its copy is named <copy>

    Examples:
      | these                             | one            | copy           |
      | "Italy"                           | "Italy"        | "Italy copy"   |
      | "Italy", "ITALY COPY"             | "Italy"        | "Italy copy 2" |
      | "Italy", "Italy copy"             | "Italy copy"   | "Italy copy 2" |
      | "Italy copy", "Italy copy 2"      | "Italy copy 2" | "Italy copy 3" |
      | "Italy", "Italy copy 2"           | "Italy copy 2" | "Italy copy"   |

  @services @ui
  Scenario Outline: One that can't be duplicated
    Given a smart collection <like this>
    When I duplicate it
    Then there is no copy, and a message says why

    Examples:
      | like this                              |
      | whose rules name a deleted keyword     |
      | whose rules this version can't read    |
      | that is gone by then                   |

  @ui
  Scenario: Collection folders
    Then a collection folder can't be duplicated: its context menu has no such item, and the one in
      the Library menu is gray
