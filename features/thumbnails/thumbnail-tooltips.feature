Feature: Tooltips of thumbnails
  Long names are cut off below the thumbnails, and the filmstrip has none. The tooltip has the full
  name, and says why a photo can't be shown and what helps.

  @ui
  Scenario Outline: The tooltip has the full name where I can't read it
    Given a photo that is shown, with a <kind> name
    When I hold the mouse still over it in <place>
    Then the tooltip <says>

    Examples:
      | kind  | place                              | says              |
      | short | the grid                           | doesn't appear    |
      | long  | the grid, with small thumbnails    | has the full name |
      | long  | the grid, with room for that name  | doesn't appear    |
      | short | the filmstrip                      | has the full name |
      | long  | the filmstrip                      | has the full name |

  @ui
  Scenario Outline: The tooltip says what is wrong
    Given a photo or video that <problem>
    When I hold the mouse still over it in the grid or in the filmstrip
    Then the tooltip has its full name, and below that the reason in the words of Loupe view
    And it says that <what helps>

    Examples:
      | problem                          | what helps                                  |
      | is missing                       | I can put it back and check for changes     |
      | is on a NAS that doesn't answer  | chidori tries again by itself               |
      | took too long to load            | I can choose Try Again in its context menu  |
      | couldn't be read                 | I can choose Try Again in its context menu  |
      | needs FFmpeg, which is missing   | I can install it and check for changes      |

  @ui
  Scenario Outline: Nothing helps
    Given a file that <problem>
    When I hold the mouse still over it in the grid or in the filmstrip
    Then the tooltip has its full name and the reason, and nothing about what helps

    Examples:
      | problem                          |
      | is damaged                       |
      | is of a kind chidori can't show  |

  @ui
  Scenario: The reason goes with the problem
    Given a photo whose thumbnail couldn't be loaded
    When it loads after all
    Then the tooltip no longer has a reason

  @ui
  Scenario: Other tooltips stay
    Given a missing photo with keywords and a label with a name of my own
    When I hold the mouse still over the badge for keywords
    Then the tooltip names the keywords
    When I hold it over the line with the label
    Then the tooltip has the whole name of the label and its color
    When I hold it beside that line, where the photo has ended
    Then the tooltip is that of the photo
    When I hold it over the triangle
    Then the tooltip is that of the photo

  @ui
  Scenario: Tooltips read nothing
    When I hold the mouse still over photos with and without a problem
    Then no file and no catalog is read for the tooltip

  @ui
  Scenario: VoiceOver has the reason too
    Given a photo that can't be shown
    When I ask VoiceOver for help about it
    Then I hear the reason and what helps
    And what it reads by itself is the same as before
