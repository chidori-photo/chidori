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
  Scenario Outline: Another file took the name of the selected photo
    Given I scrolled far into a large folder and selected a photo
    And its file was replaced by another one outside chidori, or edited there and saved under its name
    When <refresh>
    Then its place shows the new details and a new thumbnail
    And it is no longer selected, because I didn't choose the photo that is there now
    And the thumbnails of the other photos stay as they are

    Examples:
      | refresh                                    |
      | I open the folder again                    |
      | I refresh the library after the change     |
      | a scheduled rescan checks indexed folders  |
      | I index the folder again                   |

  @ui
  Scenario Outline: The selected photo is still the same one
    Given I selected a photo
    When a refresh finds that <change>
    Then it stays selected

    Examples:
      | change                                                         |
      | it was moved or renamed                                        |
      | its file is gone                                               |
      | only the date of its file changed, and its content is known    |
      | the NAS doesn't say how large its file is or when it was saved |

  @ui
  Scenario: The photo I selected disappears while the Mac is busy
    Given I scrolled to a photo that I selected, and others are selected far away
    When a check finds that this photo is gone
    Then the photos in view stay where they are
    And the grid doesn't jump to the photo that is active now

  Scenario: Some of the selected photos were replaced
    Given I selected several photos, in the grid or in Loupe view
    When a refresh finds other files under the names of some of them
    Then only the others stay selected
    And if the active one was replaced, the next selected photo is active, and the next range starts there
    But if no other was selected, Loupe view stays open and says that no photo is selected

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
  Scenario Outline: New photos don't move the ones at the start either
    Given the grid and the filmstrip are at their start, <situation>
    When a refresh finds at least a row of new photos that come first
    Then I still see the same photos at the same height in the grid
    And the filmstrip still shows the same photos in the same place
    And a button over the grid, below the messages and the filter row, says how many new photos are above

    Examples:
      | situation                                                          |
      | without a filter                                                   |
      | while a filter hides some photos                                   |
      | and a message or the filter row has come since I opened the folder |
      | and a message or the filter row has gone                           |

  @ui
  Scenario: The number of new photos above
    Given a refresh found 12 new photos before the ones in view
    When the next one finds 1,000 more there
    Then the button says "1,012 new photos above"
    When later ones no longer find 1,011 photos there, and then one more
    Then it says "1 new photo above", and is gone after that
    And VoiceOver has said the number only the first time
    And the button never took the keyboard

  @ui
  Scenario Outline: Only new photos that I haven't seen count, and only above
    Given I scrolled into a large folder, with or without a selected photo in view
    When a refresh finds <photos>
    Then the button counts <counted>

    Examples:
      | photos                                                          | counted              |
      | new ones above, between those in view, and below                | only those above     |
      | new ones above, and no longer finds as many others there        | all new ones above   |
      | new ones above, and no longer finds any of those in view        | all new ones above   |
      | a moved one above that chidori recognizes                       | none                 |

  @ui
  Scenario: Scrolling up past new photos
    Given the button says that there are 15 new photos above, 3 of them at the start of the folder
    When I scroll up past the other 12
    Then it says "3 new photos above"
    And it still does when I scroll down again

  @ui
  Scenario Outline: Going to the new photos above
    Given I selected a photo far into a folder, and the button says that there are new photos above
    When I <go there>
    Then I see the first photo of the folder, below the messages and the filter row
    And the button is gone
    And <selection> is selected

    Examples:
      | go there                               | selection       |
      | click on the button                    | the same photo  |
      | press Home or choose First Photo       | the first photo |
      | scroll to the start                    | the same photo  |

  @ui
  Scenario: The button lets me reach the photos beside it
    Given the button says that there are new photos above
    When I click right beside it
    Then I select the photo there

  @ui
  Scenario Outline: The new photos above are no longer news
    Given the button says that there are new photos above
    When I choose another <view>
    Then the button is gone

    Examples:
      | view                                     |
      | folder                                   |
      | sort order                               |
      | filter                                   |
      | setting of Show Photos in Subfolders     |

  @ui
  Scenario: New photos above while I look at a large photo
    Given the grid is at its start, or I scrolled down, and I opened Loupe view
    When a refresh finds new photos before the ones that were in the grid
    Then no button says so in Loupe view
    When I go back to the grid
    Then the photos are where they were, and the button says how many are new above them
    And if I go back to a photo farther up, it says how many are above that one
    And if I go back to one farther down, those that arrived where I was before count too

  @ui
  Scenario: A photo that comes back into the filter isn't new
    Given I filter by a color label, and scrolled down
    When a photo above fits the filter again because I undo a label, and I choose Update Photos
    Then no button says that there are new photos above

  @ui
  Scenario: All photos fit into the grid
    Given a folder with so few photos that I see all of them
    When a refresh finds a new one that comes first, and there is still room for all
    Then I see it in its place, and no button

  @ui
  Scenario: How the button comes and goes
    When the button appears
    Then it slides out from under what is above it, and slides back faster
    But with Reduce Motion it fades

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
