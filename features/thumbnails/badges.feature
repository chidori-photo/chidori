Feature: Badges over thumbnails
  A badge over the lower right corner of a photo says that it has something that I can't see in
  the thumbnail. So far there are two, for keywords and for
  missing photos (missing-photos.feature).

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
  Scenario: The badge can be seen over any photo
    Given a white, a black and a busy photo with keywords
    When I look at them in light or dark mode, with or without increased contrast
    Then the symbol of the badge has a contrast of at least 3 to 1 to what is around it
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
  Scenario: VoiceOver says that a photo has keywords
    When I go through photos with and without keywords with VoiceOver
    Then I hear "has keywords" with those that have some
    And I don't hear the badge on its own
