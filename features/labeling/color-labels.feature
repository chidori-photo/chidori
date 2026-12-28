Feature: Folder and media item color labels
  Folders and media items share one set of five named color labels. A label can
  be set or cleared, persists in the catalog, survives rescans, and is always
  shown by name as well as color. Only the folder tree shows the color alone, because
  the names of my folders need the room, and says the name in the tooltip.

  @domain
  Scenario: Labels start unset and can be set or cleared
    Given a folder and a media item with no color label
    When each receives a color label
    Then both report that label
    When each is cleared
    Then both report no color label

  @persistence
  Scenario: Labels start empty and survive reopening the catalog
    Given a catalog with a new folder and media item
    Then neither has a color label
    And setting folder and media item labels survives reopening the catalog
    And clearing a label persists as unlabeled

  @persistence
  Scenario: The catalog rejects unknown and corrupt color labels
    Given a catalog database
    When a stored label is outside the five named colors
    Then the write is rejected
    And a corrupt stored label read back reports invalid stored data

  @services
  Scenario: The catalog adapters set and clear labels identically
    Given a fake and a GRDB catalog with a folder and media items
    When labels are set and cleared
    Then both adapters return the same labeled folders and items
    And rescanning or upserting an existing item preserves its label
    And setting labels for a batch with an unknown item rolls back every change

  @ui
  Scenario: The app updates folder and selected item labels
    Given an open library with a folder and a photo
    When the user labels the folder and the selected photo
    Then the details and the grid cell show the label by name, and the folder tree its color
    And the labels persist after reopening the library

  @ui
  Scenario: Finding labeled folders at a glance
    Given a folder with a color label
    When I look at the folder tree
    Then I see a dot in the label's color right before the folder's number, without the label's name
    And the tooltip of the row says the whole label, such as "Red label"
    And VoiceOver still reads it too

  @ui
  Scenario Outline: Telling the dots in the folder tree apart
    Given five folders, each with another color label
    When I look at the folder tree in light or dark, <where>
    Then I see five different colors, and all dots are equally large

    Examples:
      | where                                                   |
      | with none of them selected                              |
      | with the folders selected, and the keyboard in the tree |
      | with the folders selected, and the keyboard elsewhere   |

  @ui
  Scenario Outline: Finding a color label in a menu at a glance
    Given an open folder with a selected photo
    When I open <the menu>
    Then I see a dot in the label's color before the name of each of the five labels
    And "No label" has no dot

    Examples:
      | the menu                                                         |
      | Color Label in the menu that a right-click on the folder opens   |
      | Folder Color Label in the Library menu                           |
      | Color Label in the Photo menu                                    |
      | Color Label in the menu that a right-click on a photo opens      |
      | Filter by Color Label in the View menu                           |
      | the label menu in the toolbar                                    |

  @services
  Scenario: The catalog labels only what the window shows
    Given a fake and a GRDB catalog with items that the window shows
    When one of the selected items has another place or file by now
    And I set or clear their labels
    Then no label changes

  @ui
  Scenario: Labeling a photo that moved meanwhile shows where things are now
    Given a check that recognized a moved photo, which the window doesn't show yet
    When I label it
    Then no label changes
    And I read that the photo has moved or changed and that I have to label it again
    And the window shows the folder as it is now
    When I label the photo that is selected then
    Then it gets the label at once

  @ui
  Scenario: The next label after a refused one never goes to another photo
    Given a selected photo that another one replaced and that isn't shown yet
    And a check that found that one in a subfolder that I see too
    When I label the selected photo twice in a row
    Then the other photo gets no label
    And I have to select it before I can label it

  @ui
  Scenario Outline: A key right after a refused change never goes to another photo
    Given a selected photo whose place another photo took, which is still there or was moved since
    And <a change> to it that was refused, also while chidori wanted to quit
    When I rate, label or add a keyword before chidori has found out which photo this is, or right after
    Then the other photo doesn't change
    And I read that the photo I chose has moved or changed
    And I have to select the other one before I can change it

    Examples:
      | a change  |
      | a rating  |
      | a label   |
      | a keyword |

  @ui
  Scenario: Labels never go to a photo that I didn't choose
    Given I selected photos in a folder or a smart collection, some of which I never scrolled to
    When other photos take the places of some of them, and stay there or are then moved
    And I scroll, refresh or select more, in any order, and choose a label
    Then either all photos that I chose have the label, or none has it and I read why
    And no other photo ever gets it

  @ui
  Scenario: Opening another folder right after a refused label
    Given a refused label, after which the window reads the selected photos again
    When I open another folder before they are read
    Then only the photos of the other folder are there

  @ui
  Scenario: Labeling a photo whose details are still loading
    Given I went to a photo in the grid or in Loupe view, and its details aren't there yet
    When I label it, and go to the next photo right away
    Then the label is on the photo that was shown when I chose it
    And I don't read that it has moved
    And in Loupe view, it doesn't matter how many photos are selected

  @ui
  Scenario: Labeling a selected photo that left the folder
    Given a selected photo that left the folder while its random order is brought up to date
    When I label it
    Then no label changes
    And I read that the photo has moved or changed and that I have to label it again
    And the window shows the folder as it is now

  @services @ui
  Scenario: Labeling all selected photos
    Given I selected all photos of a folder, and most of them aren't loaded
    When I choose a color label
    Then all of them get it, whether I saw them or not
    And the label menu in the toolbar showed the label of the active one before

  @services @ui
  Scenario Outline: The check mark in the menus of several photos
    Given I selected 40 photos, and <their labels>
    When I right-click one of them, or open the Photo menu in the menu bar
    Then the menu has Color Label for 40 Photos, and in it <what is checked>
    And the menu opens at once, also with 100,000 photos that I never scrolled to

    Examples:
      | their labels           | what is checked             |
      | all have the red label | Red label is checked        |
      | none has a label       | No label is checked         |
      | their labels differ    | nothing is checked          |

  @ui
  Scenario: The check mark in the Photo menu while I look at a large photo
    Given several photos are selected and one of them is shown large
    When I open the Photo menu in the menu bar
    Then Color Label is only about that photo, and no number is there
    And the label of that photo is checked

  @ui
  Scenario: Other photos are selected while the Photo menu is open
    Given the open Photo menu offers Color Label for several photos
    When other photos are selected by the time I choose a color label
    Then no label changes, and I read that some of the photos have moved or changed
    And no menu says about these photos which label the others had
    And so it is with a rating, and with the menus for the label and the rating below the photos

  @ui
  Scenario: Labeling from the context menu of a photo
    Given I selected several photos
    When I choose a color label in the context menu of a photo that isn't selected
    Then only that photo gets it, and Undo gives it its former label back
    When I choose a color label in the context menu of one of the selected ones
    Then all of them get it, and Undo gives each its former label back
    And with many photos, I am asked first
    But in Loupe view, only the photo shown gets it

  @services @ui
  Scenario Outline: One of the selected photos isn't the same anymore
    Given I selected all photos of a view, and most of them aren't loaded
    When a check recognizes one of them as an earlier photo <moment>
    And I choose a color label
    Then no label changes
    And I read that some of the photos have moved or changed
    When I select all photos and choose the label again
    Then all of them get it

    Examples:
      | moment                                        |
      | after I selected them                         |
      | while the label is being saved                |

  @ui
  Scenario: Labeling many photos is confirmed first
    Given I selected 100 photos or more, or some that I never scrolled to
    When I choose a color label
    Then I am asked first, with the number of photos

  @ui
  Scenario: Opening Loupe view before I answer
    Given I am asked whether several photos of the grid should get a label
    When I open Loupe view in the menu bar and then confirm
    Then all the photos that the question named have the label

  @ui
  Scenario: Too many photos for one label
    Given I selected more than 100,000 photos
    When I choose a color label
    Then no label changes
    And I read how many are selected and how many can get a label at once

  @ui
  Scenario: Clearing a label removes it everywhere
    Given a labeled folder and a labeled photo
    When the user clears each label
    Then both show no label

  @ui
  Scenario: VoiceOver reads the label menu
    Given a photo with a color label is selected in the grid or shown large
    When VoiceOver reads the label menu in the toolbar
    Then I hear that it is the color label of that photo, and which one it has

  @ui
  Scenario Outline: VoiceOver says what got a label
    Given I selected <what>
    When I set a color label
    Then VoiceOver says once which label was set, and for how many
    When I remove it
    Then VoiceOver says once that it was removed, and from how many
    When a label can't be set
    Then VoiceOver says why, and for how many of several folders it was set before that

    Examples:
      | what                        |
      | one photo                   |
      | several photos              |
      | one folder in the tree      |
      | several folders in the tree |

  @domain
  Scenario: Color labels use the five named colors
    Given the default color label set
    When I list the labels
    Then they are red, yellow, green, blue and purple
