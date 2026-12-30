Feature: Badges over thumbnails
  A badge over a lower corner of a photo says what I can't see in the thumbnail. Those for
  keywords and for missing photos (missing-photos.feature) are at the right. A video has a pill
  with a play triangle and its length at the left, so that it looks different from a photo.

  @ui
  Scenario Outline: A photo with keywords has a badge
    Given landscape, portrait and square photos, with and without keywords
    When I look at them in <place>
    Then those with keywords have a badge over the lower right corner of the photo
    And the others have none, also while they are loading

    Examples:
      | place                                 |
      | the grid, at the smallest size        |
      | the grid, at the largest size         |
      | the filmstrip, at the smallest height |
      | the filmstrip, at the largest height  |

  @ui
  Scenario Outline: The badge of a panorama stays with its thumbnail
    Given a photo with keywords that is much <shape>, in the filmstrip or in the grid
    When the photo is drawn too small for the badge and its margins
    Then the badge is in the middle of the photo's <side>, and inside the thumbnail's square
    And I can read it as well as others, in light and dark mode

    Examples:
      | shape            | side   |
      | wider than high  | height |
      | higher than wide | width  |

  @ui
  Scenario: Videos and files without a thumbnail have the badge too
    Given a video, a missing photo and an unsupported file with keywords
    When I look at them in the grid or in the filmstrip
    Then each has the badge

  @ui
  Scenario Outline: A video has a pill
    Given a photo and a video with the same picture, in landscape, portrait or square
    When I look at them in <place>
    Then the video has a pill with a play triangle over the lower left corner of its thumbnail
    And it has it too while its thumbnail loads, if it can't be loaded, and if the video is missing
    And the photo has none, and neither does a file that chidori can't show

    Examples:
      | place                                 |
      | the grid, at the smallest size        |
      | the grid, at the largest size         |
      | the filmstrip, at the smallest height |
      | the filmstrip, at the largest height  |

  @ui
  Scenario Outline: The pill says how long the video is
    Given a video that is <long>
    When I look at it where it has room
    Then its pill says "<text>"

    Examples:
      | long                              | text    |
      | 42 seconds                        | 0:42    |
      | 12 minutes and 5 seconds          | 12:05   |
      | an hour, 2 minutes and 33 seconds | 1:02:33 |

  @ui
  Scenario: Without room for the length, there is only the triangle
    Given a video that is too narrow for its length beside one badge at the right
    Then it has a square with only the triangle, whether it has such a badge or not
    And where there is room, it has its whole length

  @ui
  Scenario: A keyword doesn't take the length away
    Given an upright video of 42 seconds at the usual size of the grid
    Then its pill says "0:42"
    When I give it a keyword
    Then its pill still says "0:42"

  @ui
  Scenario: Both badges at the right can take the room of the length
    Given a narrow video whose length has room beside one badge at the right
    When it has keywords and is missing, and its length no longer has room
    Then it has a square with only the triangle

  @ui
  Scenario: The triangle stays when the length comes
    Given a video whose length isn't known yet
    Then it has a square with only the triangle
    When its length is known
    Then the triangle is still in the same place

  @ui
  Scenario Outline: Several badges
    Given a <item> with a thumbnail
    When I look at it at the smallest or the largest size, in the grid or in the filmstrip
    Then it has <right> at the right, from the corner to the left and without gaps
    And <left> at the left

    Examples:
      | item                          | right             | left     |
      | video with keywords           | keywords          | the pill |
      | missing video                 | missing           | the pill |
      | missing photo with keywords   | keywords, missing | nothing  |
      | missing video with keywords   | keywords, missing | the pill |

  @ui
  Scenario: All badges of a panorama stay with its thumbnail
    Given a missing video with keywords that is much higher than wide, or much wider than high
    When it is drawn too small for the badges and their margins
    Then they stand in the middle of it, in one row, and inside the thumbnail's square

  @ui
  Scenario: The badge can be seen over any photo
    Given a white, a black and a busy photo or video with keywords
    When I look at them in light or dark mode, with or without increased contrast
    Then the symbol or text of each badge has a contrast of at least 4.5 to 1 to what is around it
    And with increased contrast, nothing of the photo shines through the badge
    And the badge of a rejected photo is as clear as that of others

  @ui
  Scenario: A badge changes no size
    Given a photo without keywords
    When it gets some
    Then its cell, its name and its label stay in the same place

  @ui
  Scenario: The badge comes and goes with the keywords
    Given I selected several photos, whether I saw them or not
    When I give them a keyword
    Then all of them that I see have the badge at once
    When I undo that
    Then those that had no keyword before have no badge
    And the same goes for removing a keyword and for deleting it from the library

  @ui
  Scenario: Keywords that I add while the folder is read again
    Given a check reads the photos of the open folder again
    When I give one of them a keyword meanwhile
    Then it still has the badge when the check is done

  @ui
  Scenario Outline: A later change counts more than one while a folder opens
    Given a folder is still opening
    When I <change> the only keyword of a photo, and open another folder
    And I undo that there, and open the first folder again
    Then the photo has <badge>

    Examples:
      | change | badge    |
      | add    | no badge |
      | remove | a badge  |

  @ui
  Scenario: Deleting a keyword of very many photos while a folder opens
    Given very many photos have a keyword, and the window shows a few of them
    When I delete that keyword while a folder opens, or undo that
    Then only the photos that the window shows or opens are read again
    And each photo has the right badge once I see it

  @ui
  Scenario: A click on the badge shows the keywords
    Given the right panel is hidden
    When I click on the badge of a photo that isn't selected
    Then that photo is selected, and the right panel shows its keywords under Keywording
    And the photos still have the keyboard

  @ui
  Scenario: A click on the badge of one of several selected photos
    Given several photos are selected
    When I click on the badge of one of them
    Then all of them stay selected, and Keywording is about all of them

  @ui
  Scenario Outline: Everything else on the badge works as on the rest of the photo
    Given a photo with a badge
    When I <do something> there
    Then <what happens>, and the right panel stays hidden

    Examples:
      | do something                            | what happens                      |
      | double-click                            | the photo is shown large          |
      | click with Shift                        | the photos up to it are selected  |
      | click with ⌘                            | it is added to the selection      |
      | right-click                             | its context menu opens            |
      | press the button and move away with it  | the photo is selected             |

  @ui
  Scenario Outline: Whatever I do right after a click on the badge counts instead
    Given the right panel is hidden
    When I click on a badge, and <do something> before a second click would be too late
    Then the right panel stays hidden

    Examples:
      | do something                                           |
      | press a key                                            |
      | right-click                                            |
      | click elsewhere                                        |
      | open a menu                                            |
      | select another photo with VoiceOver                    |
      | open another folder                                    |
      | go to Loupe view                                       |
      | close the window                                       |
      | click a second time while chidori is busy              |

  @ui
  Scenario: The tooltip names the keywords
    Given a photo with the keywords Boats and Italy > Rome
    When I hold the mouse still over its badge
    Then the tooltip says "Keywords: Boats, Italy > Rome"

  @ui
  Scenario: The tooltip keeps up with the keywords
    Given the mouse is over the badge of a photo
    When the photo gets another keyword, or one of its keywords gets another name
    Then the tooltip no longer has the old names, and has the new ones without moving the mouse
    When its thumbnail arrives or its label changes
    Then the tooltip still names the keywords

  @ui
  Scenario: The pill of a video says in words what it means
    Given a video of 42 seconds, with or without a thumbnail
    When I hold the mouse still over its pill
    Then the tooltip says "Video, 42 seconds"
    And VoiceOver says "Video" with the video as before, and doesn't stop at the pill

  @ui
  Scenario Outline: A click on the pill of a video is a click on the video
    Given a video with keywords, and the right panel is hidden
    When I <click> on its pill in the grid or in the filmstrip
    Then <what happens>, and the right panel stays hidden

    Examples:
      | click        | what happens             |
      | click        | the video is selected    |
      | double-click | the video is shown large |

  @ui
  Scenario: VoiceOver says that a photo has keywords
    When I go through photos with and without keywords with VoiceOver
    Then I hear "has keywords" with those that have some
    And I don't hear the badge on its own
