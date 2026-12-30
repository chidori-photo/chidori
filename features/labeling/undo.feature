Feature: Undoing and redoing labels and keywords
  I can take back every color label and keyword that I gave to photos or took away
  from them, until I quit chidori. An undo never changes a photo whose file is
  another one by now.

  @domain @services
  Scenario: A change to a whole selection is one step
    Given two photos, one of which has the keyword Rome
    When I give Rome to both and undo that
    Then only the photo that had Rome before has it

  @services
  Scenario: Each photo gets back the label that it had
    Given a red, a green and an unlabeled photo
    When I make all of them green and undo that
    Then they are red, green and unlabeled again

  @services
  Scenario: Keywords that I created by mistake are gone again
    Given no keywords
    When I give a photo "Italy > Rome" and undo that
    Then there are no keywords
    When I redo it
    Then the photo has Rome, inside Italy
    And both are the same keywords as before

  @services
  Scenario Outline: A new keyword that is still used stays
    Given I gave a photo the new keyword Italy
    When <use>
    And I undo the first change
    Then Italy is still there

    Examples:
      | use                                                                      |
      | another photo got it, and that photo's file has changed since            |
      | another photo got Rome inside it, and that photo's file has changed since |

  @domain @services
  Scenario: Undo, redo and undo again
    Given I labeled a photo and gave it a keyword
    When I undo both, redo both and undo both again
    Then each time the photo has exactly what it had at that point

  @domain @services
  Scenario: A new change ends redo
    Given I undid a change
    When I label another photo
    Then there is nothing to redo
    But a label that the photo already has isn't a change

  @domain @services @ui
  Scenario Outline: A change that changed nothing
    Given I gave one photo a blue label, and then selected others that all <have>
    When I <change>
    Then a message says that nothing changed and why, and VoiceOver says it too
    And the Edit menu still has Undo Set Blue Label, because ⌘Z would take that back
    And what I could redo can still be redone
    When I press ⌘Z
    Then the blue label is undone
    And a message says so, even if I see that photo

    Examples:
      | have               | change                 |
      | have a red label   | give them a red label  |
      | have no label      | remove their labels    |
      | have Rome          | add Rome               |
      | don't have Rome    | remove Rome            |

  @ui
  Scenario: Undo before I can read that nothing changed
    Given I labeled a photo, and then made a change that is still running
    When I press ⌘Z, and that change turns out to change nothing
    Then nothing is undone, and a message says why
    When I press ⌘Z again
    Then the label is undone

  @ui
  Scenario: Undo twice while a change that changes nothing isn't the last one
    Given I gave a photo a red label
    And then I gave it red again and another photo blue, and both changes are still running
    When I press ⌘Z twice, and giving it red again turns out to change nothing
    Then both photos keep their labels, and a message says why
    When I press ⌘Z again
    Then the blue label is undone

  @ui
  Scenario: The next message about labels replaces the one before
    Given a message says that nothing changed
    When I label a folder
    Then that message stays, because it is about photos
    When a label for photos can't be set
    Then that message is gone

  @services
  Scenario: Only some of the selected photos changed
    Given two selected photos, one of which is green and has Rome
    When I make both green, add Rome to both, and undo that
    Then the first one is still green and has Rome, and the other has neither
    When I remove Rome from both and undo that
    Then only the first one has Rome

  @domain @services
  Scenario: I can see what would be undone
    Then I can tell whether there is something to undo or redo
    And what it is, such as setting a label or adding a keyword
    And afterwards which photos changed, and which of them got a label or keyword

  @services
  Scenario Outline: The file of a photo has changed since
    Given two photos to which I gave a label and a keyword
    When the file of one of them <changed>
    And I undo both changes
    Then only the other one gets back what it had
    And I learn that one photo was left out each time
    And redoing it doesn't touch that one either

    Examples:
      | changed                      |
      | has another size             |
      | has another modification time |

  @services
  Scenario Outline: Moved and missing photos get back what they had
    Given a photo that I labeled and gave a keyword to
    When it <moved>
    And I undo both changes
    Then it has neither of them, and no photo was left out

    Examples:
      | moved                                 |
      | was moved, and chidori recognized it  |
      | is missing                            |
      | is missing, and another took its name |

  @services
  Scenario: The photo that replaced mine gets nothing
    Given a photo from which I removed a label and a keyword
    When another photo takes its place, and I undo both changes
    Then the new photo has neither of them
    And I learn that a photo was left out

  @services
  Scenario: A photo that chidori recognized as an earlier one
    Given a missing photo, and a new one that I labeled and gave a keyword to
    When chidori recognizes that they are the same photo
    And I undo both changes
    Then the photo keeps the label and the keyword
    And I learn that a photo was left out

  @domain @services
  Scenario Outline: A label or keyword that the photo also got elsewhere
    Given a missing photo, and a new one in another folder
    And I gave <mark> to the new one, <when>
    And I <change>
    When chidori recognizes that they are the same photo
    And I undo what I did to the missing one
    Then the photo still has <mark>
    And I learn that a photo was left out

    Examples:
      | mark  | when                   | change                                 |
      | green | today                  | removed the red label of the missing one |
      | red   | today                  | gave red to the missing one too        |
      | red   | before I quit chidori  | gave red to the missing one too        |
      | Rome  | today                  | gave Rome to the missing one too       |
      | Rome  | before I quit chidori  | gave Rome to the missing one too       |

  @services
  Scenario: Changes after chidori recognized the photo
    Given a photo that chidori recognized, with a label and a keyword from its new item
    When I remove both, give both again and undo all of that
    Then each step is undone as usual

  @services
  Scenario: The catalog can't be written
    Given I labeled a photo
    When undoing it fails
    Then nothing has changed
    And I can still undo it

  @domain
  Scenario: Only the newest changes can be undone
    Given I made 101 changes
    Then I can undo the last 100
    And fewer if they are for more than a million photos, but always the last one

  @persistence
  Scenario: A step for a large selection stays small
    When I give the same keywords to thousands of photos
    Then the step has their list only once in memory

  @services
  Scenario: Quitting ends undo
    Given I gave a photo a label and a new keyword
    When I quit and open chidori again
    Then there is nothing to undo
    And the photo still has both

  @ui
  Scenario: The Edit menu undoes and redoes
    Given I gave a photo a red label
    Then the Edit menu has Undo Set Red Label, and Redo is disabled
    When I press ⌘Z
    Then the photo has the label it had before
    And the Edit menu has Redo Set Red Label, and Undo is disabled

  @ui
  Scenario: Undo belongs to the text that I type
    Given I gave a photo a label
    When I press ⌘Z in a text field, whether I typed something or not
    Then only the text changes, and the photo keeps its label
    When I go back to the photos
    Then the Edit menu undoes the label again

  @ui
  Scenario: Undo right after typing a keyword
    Given I added a keyword by typing it, so the field still has the keyboard
    When I press ⌘Z
    Then the photo keeps the keyword, because undo still belongs to the text
    When I press Escape and then ⌘Z
    Then the photo loses the keyword

  @ui
  Scenario: Undo after labeling a folder
    Given I gave a photo a red label, and then a folder
    Then the Edit menu says that Undo is about photos
    When I undo
    Then the folder keeps its label
    And the Edit menu still says that Redo is about photos

  @ui
  Scenario: The Edit menu names the photos only if the folder came later
    Given I gave a photo a red label, then a folder a label, and then the photo a blue one
    Then the Edit menu doesn't name the photos
    When I undo the blue label
    Then the Edit menu says that the next Undo is about photos

  @ui
  Scenario: The window shows the result at once
    Given several selected photos that I labeled
    When I undo that
    Then the grid, the filmstrip, Loupe view, the label menu and the panel show what each had before
    And my selection and the scroll position stay
    And VoiceOver says what was undone

  @ui
  Scenario: None of the changed photos is in view
    Given I labeled two photos and opened another folder
    When I undo that
    Then a message says what was undone and for how many photos
    When I go back to their folder, even while it is being undone
    Then they show the labels they had before

  @ui
  Scenario Outline: A file that chidori can't show anymore gets back what it had
    Given an unsupported file whose <mark> from when it was a photo I removed
    When I undo that while its folder loads
    Then the window shows its <mark>

    Examples:
      | mark    |
      | rating  |
      | keyword |

  @ui
  Scenario: The window says how many photos were left out
    Given I removed the label of two photos, and one of them has another file since
    When I undo that
    Then only the other one gets its label back
    And a message says that one was left out, and why

  @ui
  Scenario: Undo fails
    Given I labeled a photo, and the catalog can't be written
    When I undo that
    Then I read that it couldn't be undone
    And I can try again

  @ui
  Scenario: Undo while something else is running
    Given a change to many photos that isn't done yet
    When I press ⌘Z
    Then that change is undone once it is done
    But if it fails, nothing is undone, and a message says so
    When I label a photo while an undo is running
    Then it gets the label after that, even if I selected another one meanwhile

  @ui
  Scenario: Holding ⌘Z down
    Given I labeled two photos, one after the other
    When I hold ⌘Z down
    Then only the last label is undone

  @ui
  Scenario: A photo that gets its label back
    Given a labeled photo without a fingerprint, whose label I removed
    When I undo that
    Then chidori reads its fingerprint, so that the label follows it when it is moved
