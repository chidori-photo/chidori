Feature: Thumbnails of missing photos
  A photo or video whose file is gone keeps the thumbnail that the cache on the Mac has of it, so
  that I can tell which one it was. It is paler, and chidori still says that it is missing.

  @ui
  Scenario Outline: A missing photo keeps its thumbnail
    Given a <kind> whose thumbnail I have seen
    When its file is deleted, and the folder is checked
    Then I still see its thumbnail in the grid and in the filmstrip, but paler
    And it says "Missing" below it
    And nothing is read from the NAS for it

    Examples:
      | kind  |
      | photo |
      | video |

  @ui
  Scenario: I can tell a missing photo from a rejected one without seeing how pale it is
    Given a missing photo, a rejected one, and one that is both, with thumbnails
    When I look at them at the smallest and the largest size
    Then the missing ones have a badge with a triangle, whatever has no room below them
    And the rejected one has none
    And VoiceOver says "Missing" with the missing ones, as before

  @ui
  Scenario: Everything else about a missing photo stays as clear
    Given a missing photo with a thumbnail, keywords, a rating and a color label
    When I look at it in light or dark mode, selected or not
    Then the badge for keywords is in the corner, and the triangle beside it on the left
    And both badges, the outline of the active photo and the words below are as strong as those of others

  @ui
  Scenario: The badge says in words what it means
    Given a missing photo with a thumbnail
    When I hold the mouse still over its triangle
    Then the tooltip says that the file is missing
    And VoiceOver says "Missing" with the photo, and doesn't stop at the triangle

  @ui
  Scenario Outline: A click on the triangle is a click on the photo
    Given a missing photo with a thumbnail, and the right panel is hidden
    When I <click> on its triangle in the grid or in the filmstrip
    Then <what happens>, and the right panel stays hidden

    Examples:
      | click        | what happens             |
      | click        | the photo is selected    |
      | double-click | the photo is shown large |

  @ui
  Scenario: A missing photo without a cached thumbnail
    Given a photo whose thumbnail isn't in the cache, or is damaged there
    When its file is deleted, and the folder is checked
    Then it has the triangle in place of the thumbnail
    And nothing is read from the NAS for it

  @ui
  Scenario: While chidori looks into the cache for a missing photo
    When I look at a missing photo whose thumbnail is still being looked up
    Then it has the plain area of a photo that is loading, with the triangle only on its badge

  @services @ui
  Scenario: Another photo has the name of a missing one
    Given a labeled photo whose thumbnail I have seen
    When another photo takes its name, and the folder is checked
    Then the missing photo has its own thumbnail, and the new one has another
    And this is so too if both have the same size and modification time, but the missing one may have the triangle

  @services
  Scenario: Another photo took the name before chidori noticed
    Given a photo that I haven't seen before
    When another photo takes its name, and I see that one's thumbnail under the old name
    And the next check finds out
    Then the missing photo has the triangle, and not the thumbnail of the other one

  @services
  Scenario: The cache no longer knows whose thumbnail it has
    Given a missing photo, and a cache that lost its index
    Then the photo has the triangle
    And this is so too if I saw the photo between the two

  @services @persistence
  Scenario: Thumbnails from before chidori checked their files
    Given a cache of an earlier version of chidori
    When I look at a photo in it whose file is there
    Then I see its thumbnail as before, and nothing is read from the NAS for it
    When its file is deleted, and the folder is checked
    Then the photo has the triangle, because the thumbnail may show another one
    But a photo whose thumbnail is made now keeps it when it is missing

  @persistence
  Scenario: I go back to an earlier version of chidori
    Given a cache that this version of chidori has used
    When I open it with an earlier one
    Then thumbnails appear and are kept, in the same cache or in a new one
    But a thumbnail that it makes doesn't count as checked in this version

  @services
  Scenario: The Mac still says the size of the earlier photo
    Given another photo took the name of one that I haven't seen before
    When I see that one's thumbnail under the old name, and the Mac still says the size of the earlier one
    And the next check finds out
    Then the missing photo has the triangle, and not the thumbnail of the other one

  @services
  Scenario: The NAS doesn't say whether the file is still the same
    Given a video whose thumbnail was just made
    When looking up its file fails
    Then I see the thumbnail, but it isn't kept
    And the log says so, without the name of the file or its folder

  @services @ui
  Scenario Outline: Loupe view says that it is missing
    Given a missing <kind> with a thumbnail
    When I show it in Loupe view
    Then I see its thumbnail, as strong as any other
    And I read below it that the file is missing

    Examples:
      | kind  |
      | photo |
      | video |
