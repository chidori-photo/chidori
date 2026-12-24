Feature: Renaming and deleting keywords
  I can correct a keyword's name, and delete keywords that I don't need anymore,
  without going through my photos. Both can be undone until I quit chidori.

  @services
  Scenario: Renaming a keyword
    Given photos with the keyword Rome, which is inside Italy and has Forum inside it
    When I rename Rome to Roma
    Then the same photos have Roma, inside Italy, with Forum inside it

  @services
  Scenario: Changing only the case of a name
    When I rename rome to Rome
    Then it is called Rome

  @services
  Scenario Outline: A name that a keyword can't get
    Given the keywords Rome and Pisa in Italy
    When I rename Pisa to <name>
    Then nothing changes, and I learn why

    Examples:
      | name           |
      | ROME           |
      | Rome, Pisa     |
      | Rome > Pisa    |
      | only spaces    |

  @services
  Scenario: The same name in another place
    Given the keywords Food in Italy and Meals in France
    When I rename Meals to Food
    Then both places have Food

  @services
  Scenario: I am told what deleting a keyword deletes
    Given Italy with Rome and Pisa inside it, on three photos, one of which is missing and has both
    When I want to delete Italy
    Then I learn that this affects 3 keywords and 3 photos

  @services
  Scenario: Deleting a keyword with those inside it
    Given photos with keywords in Italy and with others
    When I delete Italy
    Then Italy and everything inside it is gone from the list and from all photos
    And the photos keep their other keywords and their labels

  @services
  Scenario: Undoing the deletion of a keyword
    Given I deleted Italy with everything inside it
    When I undo that
    Then every photo has the keywords that it had, missing ones included
    And I can still undo what I did before that

  @services
  Scenario: A photo was replaced since I deleted its keyword
    Given two photos had a keyword that I deleted
    When the file of one of them changes and I undo the deletion
    Then only the other one has the keyword
    And I learn that one photo was left out

  @services
  Scenario: The name of a deleted keyword was given to a new one
    Given I deleted Italy with Rome and Pisa inside it
    And there is another Italy by now, with another Rome inside it
    When I undo the deletion
    Then the photos have their old Rome and Pisa again, inside "Italy 2"
    And I learn that Italy is called "Italy 2" now
    And the other Italy and its photos are as they were
    And I can still undo what I did before that

  @services
  Scenario: The first free number
    Given I deleted Rome
    And there are another Rome and a "Rome 2" in the same place by now
    When I undo the deletion
    Then the keyword is called "Rome 3"

  @services
  Scenario: Undoing and redoing a new name
    Given I renamed Rome to Roma
    When I undo that, and redo it
    Then the keyword is called Rome, and then Roma

  @services
  Scenario: The old name was given to another keyword
    Given I renamed Rome to Roma
    And there is another Rome in the same place by now
    When I undo the new name
    Then the keyword is still called Roma
    And I learn that the name Rome is taken

  @services
  Scenario: Deleting that fails changes nothing
    When deleting a keyword fails halfway
    Then all keywords and photos are as they were
    And there is nothing to undo
