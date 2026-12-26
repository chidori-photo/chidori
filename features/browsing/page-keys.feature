Feature: Page through the grid
  Page Up and Page Down only scroll, as in other macOS grids. Home and End also select
  (features/browsing/selection.feature).

  Rule: The page keys move the view while the grid has the keyboard

    @ui
    Scenario Outline: A page down and up again
      Given several photos are selected, I scrolled into a folder, and <bars> the photos
      When I press Page Down
      Then the photos move up by the height that I see of the grid, less one row
      And so the row that the lower edge cut off is whole now
      And the same photos are selected, the same one is active, and the filmstrip stays where it is
      When I press Page Up
      Then the photos are where they were

      Examples:
        | bars                                    |
        | nothing covers                          |
        | messages and the filter row lie over    |

    @ui
    Scenario: The start and the end of the folder
      Given I am less than a page from the start or the end of a folder
      When I press Page Up or Page Down
      Then I see the whole first row below the messages, or the whole last one
      And pressing it again moves nothing

    @ui
    Scenario: Less than two rows have room
      Given large thumbnails in the smallest window, with a message
      When I press Page Down
      Then the photos move up by no more than one row and no more than I see, so that I miss none

    @ui
    Scenario: Paging up past new photos
      Given the button says that there are 15 new photos above, 3 of them at the start of the folder
      When I page up past the other 12
      Then it says "3 new photos above"
      And it still does when I page down again

  Rule: Home and End go to the first and the last photo

    @ui
    Scenario Outline: The photo is active already
      Given the <which> photo is active, and I paged away from it
      When I press <key>
      Then I see it again, and it is still the only one selected

      Examples:
        | which | key  |
        | first | Home |
        | last  | End  |

  Rule: While I type, the keys belong to the text

    @ui
    Scenario: The four keys in a text field
      Given I'm typing a keyword and scrolled into a folder
      When I press Page Up, Page Down, Home or End
      Then the photos stay where they are, and so does the selection
