Feature: Browse photos in a small window
  The photos keep most of the window, however small it is. The controls around
  them take little space, stay readable and don't move while I browse.

  @ui
  Scenario: The smallest window shows a full row of photos
    Given the window is as small as it gets and thumbnails have their default size
    When I open a folder with photos
    Then I see at least one full row of thumbnails
    And I still do while one or many messages tell me about problems
    And I still do when the folder is stale or couldn't be read this time
    And I still do with many messages in a wider window that is as low, with or without the sidebar
    And I still do with the right panel, next to the widest sidebar

  @ui
  Scenario Outline: No panel changes the window
    Given the window is as small as I can make it, at the edge of the screen
    When I show or hide the <panel>
    Then the window has the same size and place as before

    Examples:
      | panel       |
      | sidebar     |
      | filmstrip   |
      | right panel |

  @ui
  Scenario: Opening a window that was narrower
    Given an earlier chidori closed at the edge of the screen, with a narrower window than I can make now
    When I open chidori
    Then the window is as wide as the smallest one
    And all of it is on the screen
    But chidori doesn't move it again after I put it elsewhere

  @ui
  Scenario: Opening a window that I left partly outside of the screen
    Given chidori closed with a window that is wider than the smallest one and ends outside of the screen
    When I open chidori
    Then the window is where I left it

  @ui
  Scenario: The filmstrip makes room for the photos in a short window
    Given a photo is selected
    When a message or a short window leaves no room for a row of photos and the lowest filmstrip
    Then the filmstrip is hidden and the photos take its place
    When I make the window tall enough again
    Then the filmstrip is back and shows the selected photo

  @ui
  Scenario: A permanent scroll bar covers no photo in the filmstrip
    Given macOS always shows scroll bars, as it does with some mice
    When I look at the filmstrip
    Then its photos and what is written below them are fully visible above the scroll bar

  @ui
  Scenario: Titles of buttons are readable in the narrowest window
    Given the window is as small as it gets, with the widest sidebar and the right panel
    When I look at the buttons of the toolbars
    Then no title is cut off, also with the longest color label and sort order
    But the words "Sort:" and "label" are gone, which the symbols beside them say too
    And the rating is a star with its number, or a symbol
    And the sort order is only its name, or in random order only its symbol
    And neither is the progress of indexing below the window's title
    And I can still do everything that I can do in a wide window

  @ui
  Scenario: Nothing moves when I select a photo
    Given a folder with photos and videos is open
    When I select a photo or a video, or deselect it
    Then the photos and the thumbnail size slider stay where they are
    And they also stay when a color label has a longer name than the one before

  @ui
  Scenario: The sidebar keeps the width I give it
    When I open chidori
    Then the sidebar leaves most of the window to the photos
    When I drag its edge and then resize the window
    Then the sidebar keeps the width I gave it
    And nothing lies outside the window, also with the widest sidebar
