Feature: Remember the last folder, selection and scroll position
  The library reopens on the last browsed folder and selected item, with the
  grid and filmstrip scrolled back where the user left them, and from there on to the
  selected photo if it isn't in view. Random order is a new one then, and
  random-order.feature says where it begins.

  @ui
  Scenario: Reopening the library returns me to where I left off
    Given I left the library in a sorted folder with an item selected
    And I had scrolled the grid and the filmstrip
    When I open chidori again
    Then I see that folder with the same item selected
    And the grid and filmstrip are scrolled where I left them
    And I don't wait longer than when the library opens on the root folder

  @ui
  Scenario: Choosing another sort order before the folder is there
    Given I left the library in a large sorted folder with an item selected
    When I open chidori again and choose another sort order while the folder loads
    Then I see that folder in the new order, with the same item selected
    And the grid is scrolled to where I left it

  @ui
  Scenario: The remembered folder disappears before it is there
    Given I left the library in a large folder that no longer exists
    And I opened chidori again before it knew that
    When it finds out while the folder loads
    Then I see the root folder with no error
    And chidori remembers my place there from then on

  @ui
  Scenario: The library can't be read for a moment when chidori opens
    Given I left the library in a folder with an item selected
    When I open chidori again and the folder or the library can't be read
    Then chidori still remembers my place, also if I quit now
    When the folder can be read again and I choose Try Again
    Then I see that folder with the same item selected
    And if it was the whole library, I find my place again when I reopen chidori
    But if I open another folder instead, chidori remembers that one

  @ui
  Scenario: The remembered folder can be read again before I choose Try Again
    Given I opened chidori again and the remembered folder couldn't be read
    When it can be read again and chidori looks at the library by itself
    Then I see that folder with the same item selected
    And the message that it couldn't be loaded is gone

  @ui
  Scenario Outline: The selected photo is in view when chidori opens
    Given I left the library with a photo selected far down in a large folder
    And <where I was>
    When I open chidori again
    Then I see that photo in the grid and in the filmstrip
    And I see its details

    Examples:
      | where I was                                                |
      | I had scrolled the grid and the filmstrip away from it     |
      | I had gone there in Loupe view, far from where I opened it |

  @ui
  Scenario: The window gets its former size after the photos are there
    Given I left the library with a photo selected and in view
    When I open chidori again, and macOS then makes the window or the sidebar as large as before
    Then the grid and filmstrip are scrolled where I left them
    But once I have scrolled, another size leaves those photos in view that I scrolled to

  @ui
  Scenario: The selected photo is gone when chidori opens
    Given I left the library with a photo selected
    And that photo is in another folder now
    When I open chidori again
    Then nothing is selected
    And the grid and filmstrip are scrolled where I left them

  @ui
  Scenario: A place in another order doesn't count
    Given I had scrolled the grid in a folder
    And I then chose another sort order in a smart collection
    When I open chidori again
    Then I see that folder in the new order
    And it isn't scrolled to the photo that I had scrolled to in the earlier order

  @ui
  Scenario: The remembered folder is found again after the catalog was rebuilt
    Given I left the library in a folder
    And the catalog was rebuilt and still has that folder
    When I open chidori again
    Then I see that folder

  @ui
  Scenario: A remembered place that is gone opens the root folder
    Given the remembered place is unreadable, in another library, or a folder that no longer exists
    When I open chidori again
    Then I see the root folder with no error
    And nothing is selected and the grid starts at the top

  @ui
  Scenario: Missing items drop only the invalid selection or scroll anchors
    Given saved state for an existing folder with a missing item and one missing scroll anchor
    When the app model starts
    Then the folder is restored
    And the missing selection and invalid scroll anchor are dropped silently
    And the valid scroll anchor is still restored

  @ui
  Scenario: Scroll changes are coalesced into one off-main save
    Given repeated scroll anchor changes in quick succession
    When the debounce interval passes
    Then one save runs off the main actor with the latest anchor
