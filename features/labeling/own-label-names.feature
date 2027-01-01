Feature: My own names for the color labels
  I use the color labels for things such as "To print". I can give each a name of my own in
  Settings, and chidori then says that name everywhere instead of the color. The names are in the
  catalog, so they are in its backups too.

  A label always says more than a color: its own name, or else the word for its color. Where there
  is room for more than the name, and for VoiceOver, the color is there as a word too, as in
  "To print (blue label)". In the folder tree, only the tooltip says all that.

  @ui
  Scenario: Naming a label
    Given an open folder with photos and folders that have color labels
    When I type "To print" for the blue label in Settings and press Return
    Then the blue label is called "To print" at once: below photos in the grid and the filmstrip, in
      the toolbar below the photos and in the filter bar
    And menus, tooltips, also those of folders, and VoiceOver say "To print (blue label)"
    And so do the other places that name a label: Undo, messages, the question before I label many
      photos, what a filter is made of when I save it as a smart collection, and the rules in the
      editor of smart collections, also if that is open
    And the photos keep their labels, and the keys for the labels stay the same

  @ui
  Scenario Outline: A name is saved without Return
    Given I typed a name for a label in Settings
    When I <go on>
    Then the label has that name

    Examples:
      | go on                              |
      | go to the field of another label   |
      | click in the window with my photos |
      | close Settings                     |
      | quit chidori                       |

  @persistence @ui
  Scenario: Names stay
    Given I gave labels names of my own
    When I quit chidori and open it again
    Then they still have these names, already below the first photo that I see

  @ui
  Scenario: Taking a name away
    Given a label with a name of my own
    When I empty its field in Settings
    Then the label is called by its color again
    And the empty field shows that color

  @domain @services
  Scenario Outline: Two labels are never called the same
    Given the green label is called "Done"
    When I want to call the blue label <name>
    Then <what happens>

    Examples:
      | name        | what happens                                               |
      | "Done"      | nothing changes, because that is the green label           |
      | " DONE "    | the same, because case and spaces around it don't matter   |
      | "Red"       | nothing changes, because that is the red label             |
      | "Green"     | the same: the green label would be called that without its name |
      | "Ｒｅｄ"    | the same as for "Red", because the letters only look different |
      | "No label"  | nothing changes, because that means having no label        |
      | "blue"      | it has no name of its own, because it is called that anyway |
      | only spaces | it has no name of its own                                  |

  @domain
  Scenario: Any short text can be a name
    When I call a label "Für Oma & Opa: 10 × 15, matt 🖼️"
    Then it is called exactly that
    And a name can have 50 characters, but not 51

  @ui
  Scenario: A name that can't be used
    Given I typed the name of another label, "No label", or a name that is too long, in Settings
    When I press Return
    Then the label keeps the name that it had
    And I read why below the field and in the window, and VoiceOver says it
    And what I typed stays in the field until I change it
    And if I quit instead, chidori stays open and says so, but quits the next time

  @ui
  Scenario: Return, and then on to something else
    Given I typed a name that can't be used for a label
    When I press Return and leave the field right after that
    Then I hear and read only once why
    And pressing Return again tries it again

  @persistence @ui
  Scenario: A name that couldn't be saved
    Given I typed a name for a label, and my Mac's disk is full or the catalog is damaged
    When I press Return
    Then what I typed stays in the field, and pressing Return again saves it once the cause is gone
    But if I typed something else meanwhile, that stays, and I only read that the catalog is damaged

  @ui
  Scenario: An open smart collection
    Given an open smart collection whose rules name a label
    When I give that label a name of my own
    Then its photos aren't compared again, because the same ones fit

  @ui
  Scenario Outline: A long name below a photo
    Given a label with a name of 50 characters
    When I look at a labeled photo in <the place>
    Then the cell is as large as without a label, and its texts are where they were
    And as much of the name as fits is there after the dot
    And a tooltip has the whole name

    Examples:
      | the place                              |
      | the grid with the smallest thumbnails  |
      | the grid with the largest thumbnails   |
      | the filmstrip at its smallest size     |
      | the filmstrip at its largest size      |

  @ui
  Scenario: A photo with a long name on its label is missing
    Given a missing photo whose label has a long name
    When I look at it in the grid at any size
    Then I read "Missing" in full below it, and as much of the label's name as fits before that

  @ui
  Scenario: A photo with a long name on its label has five stars
    Given a photo with five stars whose label has a long name
    When I look at it in the grid with the smallest thumbnails
    Then a star with the number is there in place of the five, so that more of the name fits
    And that is so if the photo is missing too, and "Missing" isn't cut off

  @ui
  Scenario: A photo with a name on its label is missing in the smallest filmstrip
    Given a missing photo in the smallest filmstrip, where "Missing" is cut off even beside a color
    When its label has a name of my own
    Then "Missing" is cut off no more than beside that label's color
    And as much of the name as leaves room for that is there, at least its first letter

  @ui
  Scenario: Long names move nothing
    Given labels with names of 50 characters
    Then the toolbar below the photos has everything in the same place and size as with the smallest
      names
    And the filter bar gives its menu for the labels only a little more room, whichever is chosen
    And in the folder tree, which only shows the dot, no name takes room from a folder's name

  @ui
  Scenario: The filter in a narrow window
    Given I filter by a label with a long name
    When the filter bar has little room
    Then I see the label's dot and the beginning of its name
    And the tooltip says the whole name and the color

  @persistence
  Scenario: A catalog of an earlier version
    Given a catalog of version 0.1.20 with labels, ratings, keywords, collections and missing items
    When this version opens it
    Then everything is still there
    And all labels are called by their color until I name them

  @persistence
  Scenario: A name that was damaged in the catalog
    Given a name that chidori would never save, after a change by hand
    When chidori opens the catalog
    Then that label is called by its color, and the others keep their names
    And I can give it a new name
    And I can give another label the name that was damaged
