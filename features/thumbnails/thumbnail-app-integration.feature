Feature: Thumbnail app integration
  The app builds thumbnail requests from catalog items and the mounted root
  volume, wires the thumbnail service with a local cache, and requests
  thumbnails for visible cells while unsupported files, and missing items
  that aren't in the cache, get a symbol of their own.

  @services
  Scenario: A catalog item becomes a thumbnail request with its mounted path
    Given an indexed photo in a folder on the mounted root volume
    When the app builds the thumbnail request for that item
    Then the request uses the item's volume, relative path, size, modified time and edit version
    And the absolute path joins the volume mount path and the display path
    And an unmounted volume fails as volume unavailable

  @services
  Scenario: Opening the app creates the disposable thumbnail cache and service
    Given a temporary catalog and thumbnail cache directory
    When the environment opens
    Then the thumbnail cache index database is created
    And requesting a thumbnail stores sharded JPEG bytes under the cache directory

  @ui
  Scenario: Visible cells load thumbnails and generic tiles skip generation
    Given the library browser shows a folder with a photo and an unsupported file
    When the model requests thumbnails for those items
    Then the photo becomes a loaded thumbnail
    And the unsupported item becomes unavailable without calling the generator
    And a missing item that isn't in the cache also becomes unavailable without calling the generator

  @ui
  Scenario: Thumbnails I scroll away from stop loading
    Given the grid and the filmstrip show a photo whose thumbnail is still loading
    When I scroll away from it in one of them
    Then it goes on loading for the other one, without starting again
    When I scroll away from it there too
    Then it stops

  @ui
  Scenario: Thumbnails go on loading while I filter or open another folder
    Given the thumbnails of the photos in view are still loading
    When I filter
    Then those of the photos that are still in view go on loading and don't start again
    When I open another folder
    Then they go on loading until its photos appear, and then stop

  @ui
  Scenario: Thumbnails that are loaded ahead make room after a refresh
    Given chidori loads the thumbnails of the photos below the ones in view
    When a refresh finds many new photos between them
    Then those that are far away now stop loading
    But those that are still near go on
