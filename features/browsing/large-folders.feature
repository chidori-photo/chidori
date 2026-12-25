Feature: Scroll through a very large folder
  However far I scroll, chidori stays quick. To do that, it keeps the details and
  thumbnails of only some photos in memory. I never notice which ones: what I
  look at is complete and up to date.

  @ui
  Scenario Outline: Scrolling far away and back shows what is true now
    Given I scrolled from the start of a large folder to its end
    And meanwhile <change>
    When I scroll back to the start
    Then the first photo shows <what is new>

    Examples:
      | change                                        | what is new                        |
      | the first photo's file was changed on the NAS | its new details and a new thumbnail |
      | the first photo got another color label       | the new color label                |

  @ui
  Scenario: The selected photo keeps its details while it is far out of view
    Given I selected a photo in a large folder
    When I scroll through the whole folder
    Then I still see the name of my photo above the grid
    And I can show it in Finder and give it a color label

  @ui
  Scenario: More photos are in view than chidori keeps in memory
    Given the grid and the filmstrip show more photos than chidori keeps in memory
    When I look at them
    Then all of them show their names and thumbnails
    And none of them goes blank or loads again

  @ui
  Scenario: Thumbnails I looked at last stay
    Given chidori has as many thumbnails in memory as it keeps
    And I scrolled back to photos I had seen before
    When I scroll on to new photos
    Then the photos I went back to still have their thumbnails
    And those I haven't looked at for longest load theirs again

  @ui
  Scenario: Thumbnails use limited memory
    Given I look at more photos than chidori keeps thumbnails of
    When it counts their memory
    Then it counts what the pictures need, not the much smaller files they come from
    And the grid, the filmstrip and Loupe view share the pictures

  @ui
  Scenario: Thumbnails I don't see make room when memory is short
    Given I scrolled through a large folder
    When the Mac runs short of memory
    Then the thumbnails out of view are freed, and nothing in view changes
    And they load again when I scroll back to them

  @ui
  Scenario: Scrolling back shows thumbnails at once
    Given chidori still has the thumbnails of photos I scrolled away from
    When I scroll back to them
    Then they are there with their cells, without a placeholder first

  @ui
  Scenario: A photo changes while its thumbnail is about to load
    Given a photo comes into view
    When its file turns out to have changed on the NAS
    Then the thumbnail of the new file appears, never the old one

  @ui
  Scenario: Placeholders stay visible in every appearance
    Given photos in view are still loading and show a placeholder symbol
    When I switch to Dark Mode, increase the contrast or make the thumbnails larger
    Then the placeholder symbols stand out from the background and fill their place
