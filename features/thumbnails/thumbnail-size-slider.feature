Feature: Thumbnail size slider
  The folder grid exposes a thumbnail size slider that resizes recycled grid
  cells while the filmstrip keeps its compact strip size.

  @ui
  Scenario: The slider resizes grid cells within a bounded range
    Given the library browser has a default thumbnail size
    When the user moves the thumbnail size slider
    Then the grid cell size follows the slider side length
    And values below or above the range clamp to the nearest bound
    And the filmstrip keeps its compact cell size regardless of the grid slider
