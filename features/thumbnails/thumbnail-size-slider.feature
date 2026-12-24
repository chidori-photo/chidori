Feature: Thumbnail size slider
  I choose how large the thumbnails of the grid are. They always fill the rows, so
  each size is one number of columns. The filmstrip has a size of its own.

  @ui
  Scenario Outline: Each step has an effect
    Given a folder with many photos is open
    When I go one step with <control>
    Then the grid has one column fewer, with larger thumbnails, or one more, with smaller ones
    And the slider stands at the size that I see, and VoiceOver reads it
    When the thumbnails would get larger than 320 or smaller than 96 points
    Then there is no further step

    Examples:
      | control                       |
      | the slider and VoiceOver      |
      | the items in the View menu    |
      | the keys with plus and minus  |

  @ui
  Scenario: The window's width doesn't change what I chose
    Given I chose a size
    When I make the window small and then as large as before
    Then the thumbnails have the size I chose
    And the slider stood at the size I saw all the time

  @ui
  Scenario: The keys of Lightroom Classic
    Given the grid or the filmstrip has the keyboard
    When I press the key with the plus sign, without Shift or Command
    Then the thumbnails get larger
    And the minus key makes them smaller
    But in Loupe view, and while I type, their size stays
