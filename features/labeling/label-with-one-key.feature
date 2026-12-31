Feature: Labeling photos with one key
  I go through my photos with the keyboard: 6 gives the red label, 7 yellow, 8 green, 9 blue
  and P purple, and U removes the label. With Shift, the next photo follows. The keys work as
  those in rate-with-one-key.feature do, and color-labels.feature says which photos a label
  may go to.

  @ui
  Scenario Outline: Each label has a key
    Given a selected photo with another label
    When I press <key>, also with Caps Lock or on the number pad
    Then it has <label>
    When I press Shift and <key>
    Then the next photo is selected too

    Examples:
      | key | label            |
      | 6   | the red label    |
      | 7   | the yellow label |
      | 8   | the green label  |
      | 9   | the blue label   |
      | P   | the purple label |
      | U   | no label         |

  @ui
  Scenario Outline: One key labels all selected photos
    Given I selected several photos with different labels in the <place>
    When I press <key>
    Then all of them have <label>, and no other photo changes
    And Undo gives each back what it had before

    Examples:
      | place      | key | label            |
      | grid       | 8   | the green label  |
      | filmstrip  | P   | the purple label |
      | grid       | U   | no label         |
      | Loupe view | 8   | the green label  |

  @ui
  Scenario: Pressing the same label key again changes nothing
    Given a photo with the green label
    When I press 8
    Then it still has it
    And I read that nothing changed, because it already has a green label

  @ui
  Scenario: The label and the rating don't touch each other
    Given a photo with the blue label and four stars
    When I press U
    Then it has no label and still four stars
    When I press 9 and then 0
    Then it has the blue label and no rating

  @ui
  Scenario Outline: With Shift, the next photo follows a label
    Given a photo is selected in <view>
    When I press Shift and <key> three times, as quickly as I like
    Then that photo and the two after it have <label>
    And the photo after those is selected, and keeps its own label

    Examples:
      | view          | key | label            |
      | the grid      | 8   | the green label  |
      | Loupe view    | P   | the purple label |
      | the filmstrip | U   | no label         |

  @ui
  Scenario: Holding a label key down labels once
    When I hold down Shift and 8
    Then only the photo that was selected gets the green label

  @ui
  Scenario Outline: The label keys belong to what has the keyboard
    Given <what> has the keyboard, and a photo is selected
    When I press the keys for labels, with and without Shift
    Then no label of a photo or folder changes
    And <what happens there>

    Examples:
      | what                          | what happens there      |
      | the field for adding keywords | the text is typed there |
      | the folder tree               | the tree gets the keys  |
      | a sheet or another window     | nothing happens         |

  @ui
  Scenario: A label key after opening chidori
    Given a photo was selected when I quit
    When I open chidori again, and press 8 once I see it selected
    Then it has the green label

  @ui
  Scenario Outline: A label key labels only what I see selected
    Given <this isn't in view yet>
    When I press a key for a label or a rating
    Then no photo changes, neither one of the folder before nor one that comes

    Examples:
      | this isn't in view yet                             |
      | the folder that I opened                           |
      | the photo that is selected again after a new start |

  @ui
  Scenario Outline: chidori selects other photos right when I press a label key
    Given a photo is selected
    When <this happens>, and I press 8 before I see that another photo is selected now
    Then no photo changes, and I read that the photo has moved or changed
    When I press 8 once I see the other photo selected
    Then it has the green label

    Examples:
      | this happens                                               |
      | Go to Folder shows a photo, also in the folder that's open |
      | a filter hides the photo, and the next one is selected     |
      | one of two selected photos leaves the folder               |

  @ui
  Scenario: chidori deselects a photo that I don't see large right when I press a label key
    Given Loupe view is open and I selected several photos
    When one that isn't shown large leaves the folder, and I press 8 before I see that fewer are selected
    Then no photo changes, and I read that some have moved or changed
    When I press 8 once I see how many are left
    Then these have the green label

  @ui
  Scenario: Typing quickly
    Given a photo is selected, in the grid or in Loupe view
    When I press the right arrow key and then 8, faster than the window shows the next photo
    Then the next photo has the green label

  @ui
  Scenario: Without the window, the keys label nothing
    Given I selected a photo and closed the window
    When I press a key for a label
    Then no label changes, and Color Label in the Photo menu is gray
    When I open the window again
    Then the keys work at once

  @ui
  Scenario: Without a selected photo, a label key says so
    Given no photo is selected
    When I press 6
    Then I read that I have to select a photo or video first

  @ui
  Scenario: Many photos are confirmed before the next one follows
    Given I selected 100 photos or more, or some that I never scrolled to
    When I press Shift and 8
    Then I am asked first, as when I choose the label in a menu, and they stay selected
    When I confirm
    Then all of them have the green label, and the next photo is selected
    But without Shift, they stay selected after that too

  @ui
  Scenario: Labeling a photo with a key while its details are loading
    Given I went to a photo, and its details aren't there yet
    When I press Shift and 9
    Then that photo gets the blue label, and the next one none

  @ui
  Scenario: A label is refused after I went on
    Given a photo that has another file since I selected it
    When I press Shift and 8 twice
    Then only the second photo gets the green label
    And I still read that the first one has moved or changed

  @ui
  Scenario: A second key after a refused label
    Given a selected photo whose place another photo took
    When I press 8, and again before chidori has found out which photo this is
    Then the other photo gets no label
    And I have to select it before I can label it

  @ui
  Scenario: A photo key while a folder gets its label
    Given I gave a folder a label that is still being saved, also with a filter
    When I press 8 or 3
    Then the selected photo gets the green label or three stars

  @ui
  Scenario: Messages about folders and photos stand beside each other
    Given a photo refused a label, or I read what was undone
    When I give a folder a label, or it can't get one
    Then I still read the message about the photo
    When a folder couldn't get its label, and I label photos
    Then I still read the message about the folder

  @ui
  Scenario: A label key while the filter works
    Given a filter for photos without a label
    When I press 6, Shift with 9, and 6 on the next photo, as quickly as I like
    Then the first photo is blue and the next one red, and both stay in view

  @ui
  Scenario: The Photo menu shows the keys for labels
    When I open Color Label in the Photo menu
    Then each label is there with its key, and once more with the next photo
    But Color Label in a context menu, for folders and for the filter has no keys
