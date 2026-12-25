Feature: Refresh a folder without losing my place
  When the open folder changes on disk, chidori shows the changes and leaves
  everything else as it was, however far I have scrolled.

  @ui
  Scenario Outline: A refresh keeps my place in a large folder
    Given I scrolled far into a large folder and selected a photo
    And another file was added to the folder outside chidori
    When <refresh>
    Then the new file appears
    And my photo stays selected
    And the photos and thumbnails I already saw stay as they are
    And if I scrolled away from my photo, I'm not taken back to it

    Examples:
      | refresh                                    |
      | I open the folder again                    |
      | I refresh the library after the change     |
      | a scheduled rescan checks indexed folders  |

  @ui
  Scenario: Scrolling while a folder is still being checked isn't undone
    Given I opened a large folder and chidori is still checking it for changes
    When I scroll far into it and select a photo before the check ends
    Then my photo stays selected and the photos I scrolled to stay visible

  @ui
  Scenario Outline: The selected photo changed on disk
    Given I scrolled far into a large folder and selected a photo
    And that photo was changed outside chidori
    When <refresh>
    Then it stays selected and shows its new details and a new thumbnail
    And the thumbnails of the other photos stay as they are

    Examples:
      | refresh                                    |
      | I open the folder again                    |
      | I refresh the library after the change     |
      | a scheduled rescan checks indexed folders  |
      | I index the folder again                   |

  @ui
  Scenario Outline: New photos don't move the ones I look at
    Given I scrolled into a large folder and <selection>
    When a refresh finds new photos before the ones in view, or no longer finds some of them
    Then I still see the same photos at the same height in the grid
    And the filmstrip still shows the same photos in the same place
    But both may show other photos if more than 100,000 are new there at once and I don't see my active photo

    Examples:
      | selection                            |
      | nothing is selected                  |
      | I still see my active photo          |
      | I scrolled away from my active photo |

  @ui
  Scenario Outline: At the start, I see new photos that come first
    Given the grid and the filmstrip are at their start, <situation>
    When a refresh finds new photos that come first, or no longer finds the first ones
    Then both are at their start and show the photos that come first now
    And none of these is below a message or the filter row
    But if I saw my active photo in one of them and it is still there, it stays in place

    Examples:
      | situation                                                          |
      | without a filter                                                   |
      | while a filter hides some photos                                   |
      | and a message or the filter row has come since I opened the folder |
      | and a message or the filter row has gone                           |

  @ui
  Scenario: Only I go to another photo
    Given I selected two photos that are far apart, and look at the active one
    When a refresh no longer finds the active one, or finds another photo in its place
    Then the other one is active
    But the grid and the filmstrip stay where they are
    And in Loupe view, which shows the other photo now, the filmstrip goes there too

  @ui
  Scenario: A refresh while I filter
    Given a filter hides some photos, and I scrolled down
    When a refresh finds new photos that fit, or no longer finds some of those in view
    Then the photos in view stay where they are, as without a filter
    And also if another of my selected photos becomes the active one

  @ui
  Scenario: Thumbnails go on loading during a refresh
    Given the thumbnails of the photos in view are still loading, in the grid and in the filmstrip
    When the folder is refreshed, also several times
    Then those of the photos that are still in view go on loading and don't start again
    And those of the photos that are out of view now stop

  @ui
  Scenario: The selected item left the folder
    Given a photo was renamed outside chidori and shows as one missing and one new item
    And I scrolled far into the folder and selected the new item
    When a scheduled rescan finds that both are the same photo
    Then only the renamed photo is left and nothing is selected
    And the thumbnails of the other photos stay as they are

  @ui
  Scenario: Photos I scrolled away from are up to date when I scroll back
    Given I scrolled through a large folder and back to its start
    And a photo further down was changed outside chidori
    When the folder is refreshed and I scroll to that photo
    Then it shows its new details and a new thumbnail

  @ui
  Scenario: A photo whose new details can't be read keeps its old ones
    Given I scrolled far into a large folder
    When the folder is refreshed but a photo's details can't be read
    Then the photo stays visible with the details it had
    And it shows its new details when I scroll to it again and they can be read

  @ui
  Scenario: A photo that is gone when I scroll back to it
    Given I scrolled through a large folder and back to its start
    When I scroll to a photo that chidori no longer lists in this folder
    Then it is shown as unavailable instead of with old details

  @ui
  Scenario: Opening a folder that no longer exists keeps my place
    Given I scrolled far into a large folder and selected a photo
    When I open another folder that no longer exists
    Then I see an error and the first folder with the same photo selected
    And photos that changed meanwhile show their new details when I scroll to them

  @ui
  Scenario Outline: A color label I set during a refresh stays
    Given I opened a folder and selected its first photo
    When I give <what> a color label while the library is being refreshed
    Then <what> still shows the color label after the refresh
    And it does after more refreshes, also if I set another label during each
    And new files the refresh found appear

    Examples:
      | what       |
      | the photo  |
      | the folder |

  @ui
  Scenario: A new color label keeps the thumbnail
    Given I scrolled far into a large folder and selected a photo
    When I give the photo a color label while the folder is being refreshed
    Then the photo shows the color label and keeps its thumbnail
