Feature: Rows of the grid
  The thumbnails grow a little to fill each row, so that the space goes to the
  photos and not to the gaps between them.

  @ui
  Scenario: The gaps stay narrow in every window
    Given a folder with many photos is open
    When I look at the grid in a large window or in the smallest one
    Then the gaps between the thumbnails are 12 points wide
    And all rows look alike, also the last one, which has fewer photos

  @ui
  Scenario: The thumbnails follow the width of the window
    When I make the window wider or narrower
    Then the thumbnails grow or shrink with it, a point at a time, until another column fits
    And they are never smaller or larger than the size slider allows
    And a permanent scroll bar doesn't change their size when it appears

  @ui
  Scenario: I keep my place
    Given I have scrolled down in a large folder and selected a photo
    When I change the width of the window or the thumbnail size
    Then the photo at the top stays in view, and my selection stays
    And going back to the former width or size shows the same photos as before
