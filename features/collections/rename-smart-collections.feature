Feature: Renaming smart collections
  I give a smart collection or a collection folder another name. Everything stays about the same
  one.

  @ui
  Scenario Outline: Another name
    Given <this> is highlighted, or I right-click it
    When I choose <title> in the Library menu, or Rename… in the context menu
    Then a sheet has its name, and I can type another one
    And after saving, it is in the order of its new name, highlighted and in view, also if the list was hidden
    And VoiceOver says both names

    Examples:
      | this                | title                     |
      | a smart collection  | Rename Smart Collection…  |
      | a collection folder | Rename Collection Folder… |

  @ui
  Scenario Outline: The open smart collection stays open
    Given a smart collection in a collection folder is open, and a photo is selected
    When I rename <this>
    Then its photos stay in their order, and the same photo is selected
    And the title and the details have the new name

    Examples:
      | this                                  |
      | the smart collection                  |
      | the collection folder that it is in   |

  @ui
  Scenario: A name that can't be used
    Given "Trips" and "Italy" are beside each other
    When I type "TRIPS" as the name of "Italy"
    Then I read that there is already a collection folder with this name, and can't save
    But "ITALY" is fine, because it is its own name

  @ui
  Scenario: The name was taken meanwhile, or what I rename is gone
    When I save a name that chidori didn't know to be taken, or for something that is gone by then
    Then nothing changes, and the sheet stays with my text and the reason

  @ui
  Scenario: The same name again
    When I save the name that it has
    Then the sheet closes, and nothing is said to be renamed

  @ui
  Scenario: A name that can't be read
    Given a smart collection whose name can't be read
    When I give it a name
    Then it can be opened again
