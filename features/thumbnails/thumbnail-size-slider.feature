Feature: Thumbnail size slider
  The folder grid exposes a thumbnail size slider that resizes recycled grid
  cells while the filmstrip keeps its compact strip size.

  @ui
  Scenario: The slider resizes grid cells within a bounded range
    Given the library browser has a default thumbnail size
    When the user moves the thumbnail size slider
    Then the grid has as many columns as have room at that size, and its cells grow to fill the rows
    And values below or above the range clamp to the nearest bound
    And the filmstrip keeps its compact cell size regardless of the grid slider

  @ui
  Scenario: The keys of Lightroom Classic
    Given the grid or the filmstrip has the keyboard
    When I press the key with the plus sign, without Shift or Command
    Then the thumbnails get larger
    And the minus key makes them smaller
    But in Loupe view, and while I type, their size stays
