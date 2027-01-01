Feature: Going on with the other photos if some of the selected ones have changed
  Photos can be moved or replaced on the NAS while they are selected. A label, a rating or a keyword
  then reaches none of the selected photos, so that no other photo gets it. The message says how many
  it was about, and a button gives the same to those that are still selected. When a change is
  refused is in color-labels.feature, ratings.feature and edit-keywords.feature.

  @ui
  Scenario Outline: I read how many photos changed, and go on with the others
    Given 6 selected photos, of which 2 are others by now on the NAS
    When I <change them>
    Then none of the 6 changes
    And I read "2 of 6 photos changed on the NAS and are no longer selected", and that <none got it>
    And the message has the button <button>
    When I press it
    Then exactly the 4 photos that are still selected changed in this way
    And the message is gone, and one undo takes the change back from all 4
    And so it is in Loupe view

    Examples:
      | change them            | none got it               | button                          |
      | give them a red label  | none got the red label    | Label the Other 4               |
      | take their labels away | no color label was removed | Remove Label from the Other 4  |
      | give them three stars  | none got 3 stars          | Rate the Other 4                |
      | reject them            | none was rejected         | Reject the Other 4              |
      | take their stars away  | no rating was removed     | Remove Rating from the Other 4  |
      | add Rome               | Rome wasn't added         | Add to the Other 4              |
      | remove Rome            | Rome wasn't removed       | Remove from the Other 4         |

  @ui
  Scenario: It asks what the change itself asks
    Given the message offers to label the other photos, and I never scrolled to some of them
    When I press the button
    Then I am asked first, with the number of these photos
    And none of them has the label before I say yes

  @ui
  Scenario: The keywords are still the ones that I meant
    Given I answered which Paris I mean, and then some of the selected photos were others by now
    When I press Add to the Other 4
    Then they get this Paris, without another question
    But if there is yet another Paris by then, I am asked again, and only the 4 photos get my answer

  @ui
  Scenario Outline: The button is only for the photos in front of me
    Given the message offers to label the other 4 photos
    When <I go on>
    Then the button is gone, and the message stays
    And the button doesn't come back if I select the same 4 photos again

    Examples:
      | I go on                                    |
      | I select another photo as well             |
      | I no longer select one, and then again     |
      | I choose a filter                          |
      | I choose a filter, and clear it            |
      | I sort or shuffle the photos               |
      | I show or hide photos in subfolders        |
      | chidori finds out that one more has changed |

  @ui
  Scenario: Another folder
    Given the message offers to label the other 4 photos
    When I open another folder
    Then the message is gone, and no photo there gets the label

  @ui
  Scenario Outline: The button stays while I only look
    Given the message offers to label the other 4 photos
    When <I look>
    Then the button is still there, and labels these 4

    Examples:
      | I look                                          |
      | I open Loupe view                               |
      | I go to the next of the selected photos there   |
      | chidori finds a new photo in the folder         |
      | I rate the 4 photos                             |

  @ui
  Scenario: One more photo has changed when I press the button
    Given the message offers to label the other 4 photos
    And one of them is another one by now on the NAS, which chidori doesn't know yet
    When I press the button
    Then none of the 4 gets the label
    And I read that 1 of 4 photos changed on the NAS and is no longer selected
    And the button now says Label the Other 3

  @ui
  Scenario: I hold the mouse button down while something changes
    Given I press the button and haven't let go yet
    When another photo is selected or deselected meanwhile
    And I let go
    Then no photo gets the label

  @ui
  Scenario Outline: There is nothing to go on with
    When a label is refused <because of this>
    Then I read why, and the message has no button

    Examples:
      | because of this                                                          |
      | I selected a single photo, and it has changed                            |
      | all selected photos have changed                                         |
      | I see the picture of another file, and chidori is still checking its folder |
      | I have selected other photos meanwhile                                   |

  @ui
  Scenario: A photo that couldn't be read isn't said to have changed
    Given some selected photos that I never scrolled to, which the catalog couldn't read
    When I label all selected photos
    Then none gets the label, and I read how many couldn't be read, not that they changed

  @ui
  Scenario: Two changes in a row are refused
    Given 6 selected photos, of which 2 are others by now on the NAS
    When I give them a label and a rating, one right after the other
    Then there are two messages, and each has a button for its change
    But if I add two keywords one after the other, one message names both, and it has no button
