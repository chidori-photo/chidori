Feature: Rating photos with one key
  I go through my photos with the keyboard: 1 to 5 give stars, X rejects, and 0 takes either
  away. With Shift, the next photo follows. Rejected means that I want to delete the photo
  later, and chidori deletes nothing. ratings.feature says what the catalog does with ratings.

  @ui
  Scenario Outline: One key rates all selected photos
    Given I selected several photos in the <place>
    When I press <key>
    Then all of them <have>, and no other photo changes
    And Undo gives each back what it had before

    Examples:
      | place      | key | have                  |
      | grid       | 4   | have four stars       |
      | filmstrip  | X   | are rejected          |
      | grid       | 0   | have no rating        |
      | Loupe view | X   | are rejected          |

  @ui
  Scenario: Stars and rejected replace each other
    Given a rejected photo
    When I press 3
    Then it has three stars and isn't rejected
    When I press X and then 0
    Then it has no rating

  @ui
  Scenario: Pressing the same key again changes nothing
    Given a rejected photo
    When I press X
    Then it is still rejected
    And I read that nothing changed, because it is already rejected

  @ui
  Scenario Outline: With Shift, the next photo follows
    Given a photo is selected in <view>
    When I press Shift and <key> three times, as quickly as I like
    Then that photo and the two after it <have>
    And the photo after those is selected, and has no rating

    Examples:
      | view       | key | have            |
      | the grid   | X   | are rejected    |
      | Loupe view | 2   | have two stars  |

  @ui
  Scenario Outline: With Shift after several selected photos
    Given three photos are selected and the first one is the active one, in <view>
    When I press Shift and X
    Then these three are rejected, and only the photo after the first one is selected
    When I press Shift and 2
    Then only that one has two stars, and the others are still rejected

    Examples:
      | view       |
      | the grid   |
      | Loupe view |

  @ui
  Scenario: With Shift where no photo follows
    Given several photos are selected and the last one of the folder is the active one
    When I press Shift and X
    Then all of them are rejected, and only the last one is still selected

  @ui
  Scenario: Holding a key down rates once
    When I hold down Shift and X
    Then only the photo that was selected is rejected

  @ui
  Scenario Outline: The keys belong to what has the keyboard
    Given <what> has the keyboard, and a photo is selected
    When I press X, 3 and Shift with X
    Then no photo gets a rating
    And <what happens there>

    Examples:
      | what                         | what happens there      |
      | the field for adding keywords | the text is typed there |
      | the folder tree              | the tree gets the keys  |
      | another window               | nothing happens         |

  @ui
  Scenario: Without the window, the keys rate nothing
    Given I selected a photo and closed the window
    When I press X, or a key for stars
    Then no photo gets a rating, and Rating in the Photo menu is gray
    When I open the window again
    Then the keys work at once

  @ui
  Scenario: Without a selected photo, a key says so
    Given no photo is selected
    When I press X
    Then I read that I have to select a photo or video first

  @ui
  Scenario: The menus have the ratings too
    When I open the Photo menu in the menu bar, or right-click a photo
    Then Rating has no rating, one to five stars and rejected
    And the one that all these photos have is checked
    And only the menu bar shows the keys, and offers the same with the next photo

  @ui
  Scenario: Rating a photo that isn't selected
    Given I selected several photos
    When I choose a rating in the context menu of another photo
    Then only that one gets it, and my selection stays

  @ui
  Scenario: The open menu named other photos
    Given the open Photo menu offers Rating for several photos
    When other photos are selected by the time I choose a rating
    Then no rating changes, and I read that some of the photos have moved or changed

  @ui
  Scenario: Files that chidori can't show are left out
    Given I selected two photos and an unsupported file
    When I press 5
    Then both photos have five stars
    And I read that one file was left out
    And the menus said Rating for 2 Photos

  @ui
  Scenario: Only files that chidori can't show
    Given I selected only unsupported files
    Then their context menu has no ratings
    When I press X
    Then I read that nothing changed and why
    But the rating of a file from when it could be shown can still be removed

  @ui
  Scenario Outline: A selected photo isn't the same anymore
    Given I selected all photos of a folder, and most of them aren't loaded
    When <a photo> has another file since I selected it
    And I press X
    Then no photo is rejected
    And I read that some of the photos have moved or changed
    When I press X again
    Then all but that one are rejected, because it is no longer selected

    Examples:
      | a photo                    |
      | one that I saw             |
      | one that I never scrolled to |

  @ui
  Scenario: Rating a photo whose details are still loading
    Given I went to a photo, and its details aren't there yet
    When I press 4, and go to the next photo right away
    Then the photo that was selected when I pressed the key has four stars, and the next one none
    And the context menu can also rate a photo that is still loading and isn't selected

  @ui
  Scenario Outline: No other photo ever gets a rating
    Given <place> where photos are moved and replaced by others while I work
    And I selected some photos, whether I saw them or not
    When I scroll, refresh or select more, in any order, and rate the photos
    Then either all photos that I chose have the rating, or none has it and I read why
    And no other photo ever gets it

    Examples:
      | place                        |
      | a folder                     |
      | a folder with its subfolders |
      | a smart collection           |

  @ui
  Scenario: A photo that no longer fits the open smart collection
    Given a smart collection for photos that aren't rejected is open
    When I reject one of them
    Then it stays where it is and is still selected, and I see that it is rejected
    And it is gone once I open the smart collection again

  @ui
  Scenario: Many photos are confirmed first
    Given I selected 100 photos or more, or some that I never scrolled to
    When I press X
    Then I am asked first, with the number of photos
    When I confirm, and the same photos are still selected
    Then all of them are rejected
    But if other photos are selected by then, no rating changes, and I read why

  @ui
  Scenario: Too many photos for one rating
    Given I selected more than 100,000 photos
    When I press X
    Then no rating changes, and I read how many can be rated at once

  @ui
  Scenario: The rating is below the photo
    Given photos with one to five stars, a rejected one and an unrated one
    When I look at the grid or the filmstrip
    Then each has its rating at the left below it, and its color label at the right
    And the grid shows as many stars as it has if they have room, and the filmstrip a star with the number
    And no cell changes its size, and all texts stay easy to read, in light and dark
    And VoiceOver says the rating with the photo

  @ui
  Scenario: A rejected photo is dimmed and stays where it is
    When I reject a photo
    Then it is dimmed in the grid and in the filmstrip, and has a symbol below it
    And it stays in its place, and the outline of a selected photo is as strong as before
    When I take that back
    Then it looks as before

  @ui
  Scenario: Loupe view shows the rating
    Given a photo with a rating or a rejected one is shown large
    Then the rating is in the menu below it, and nothing covers or dims the large photo
    And VoiceOver says it with the photo

  @ui
  Scenario: VoiceOver says what was rated
    When I rate photos, reject them or remove their ratings
    Then VoiceOver says once what happened, and to how many

  @services
  Scenario: The ratings of many photos are found at once
    Given several items in the catalog
    When the menu asks which ratings they have
    Then it gets the different ones
    And an unsupported file only counts if it has a rating from before
