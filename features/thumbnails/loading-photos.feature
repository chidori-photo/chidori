Feature: Photos that are still loading
  Thumbnails come from the cache on the Mac within a moment, but from the NAS they can take seconds.
  Until then, each photo has a plain gray area in its place. Nothing blinks, and nothing moves when
  the photo arrives.

  @ui
  Scenario Outline: A plain area in the shape of the photo
    Given a <photo> whose thumbnail isn't there yet
    When it comes into view in the grid or in the filmstrip
    Then a plain gray area is in its place, <shape>
    And there is no symbol on it and no word about loading

    Examples:
      | photo                                                      | shape                            |
      | photo                                                      | in the shape of the photo        |
      | photo whose file lies on its side, but which I see upright | in the shape of the upright photo |
      | photo whose size chidori doesn't know                      | which fills the square           |
      | photo whose details aren't loaded yet                      | which fills the square           |

  @ui
  Scenario: Nothing but the photo changes when it arrives
    Given a photo or video with keywords, a rating and a color label is loading
    When its thumbnail arrives
    Then its badges stay in the same place
    And its name and the line below it stay the same

  @ui
  Scenario: Details that aren't loaded yet
    Given a photo whose details aren't loaded yet
    When I look at it in the grid
    Then there is no name below it until they are

  @ui
  Scenario: A symbol after a second
    Given photos in view are loading
    When I have waited for a second
    Then those that aren't there yet have a small symbol in the middle, that of a photo or of a video
    And it is above their badges where it would be behind them
    When the folder is read again
    Then they keep the symbol
    When I scroll to others that are loading
    Then those have none until I have waited for them too

  @ui
  Scenario: The tooltip says it too
    Given a photo that I have waited for longer than a second
    When I hold the mouse still over it
    Then the tooltip has its name, and below that that it is still loading

  @ui
  Scenario: A photo that I waited for fades in
    Given a photo in view is loading
    When its thumbnail arrives
    Then it takes the place of the plain area with a short fade
    But with Reduce Motion it is there at once

  @ui
  Scenario Outline: Otherwise photos are there at once
    When <something happens>
    Then the photos in view are there at once, and none of them fades

    Examples:
      | something happens                                        |
      | photos arrive while I scroll                             |
      | I scroll to photos whose thumbnails are there already    |
      | the folder is read again                                 |
      | a photo in view gets another color label or rating       |
