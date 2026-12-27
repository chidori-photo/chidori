Feature: The Dock icon shows how far indexing is
  An index job can run for hours, also without the window. The icon has a thin bar
  meanwhile. Checks for changes and backups don't get one: checks run every day and
  can take hours, so the bar would be there most of the time.

  @ui
  Scenario: I see how far indexing is
    Given I chose folders to index
    When indexing runs, with or without the window
    Then the icon in the Dock has a thin bar at the bottom that fills up
    And it changes at most once a second, and only if it looks different then
    When indexing is done
    Then the icon looks as usual again, without bouncing and without a sound

  @services @ui
  Scenario: More folders turn up
    Given the bar shows how far indexing is
    When indexing finds subfolders that nobody knew of
    Then the bar waits and never moves back
    And it isn't nearly full while whole folders that I chose are still to come

  @ui
  Scenario: Nobody knows yet how much there is
    Given I start to index
    When chidori knows only of a single folder to read
    Then the icon has no bar

  @ui
  Scenario Outline: Indexing is paused
    Given the bar shows how far indexing is
    When <this happens>
    Then the bar stays where it is, with a pause sign above it
    When I resume indexing
    Then the sign is gone, and the bar goes on from there

    Examples:
      | this happens                                 |
      | I pause indexing                             |
      | the NAS goes away                            |
      | several folders in a row can't be read       |

  @ui
  Scenario Outline: Something else goes wrong while a job is paused
    Given a job is paused, and the icon has its bar
    When <this fails>
    Then the bar stays where it is, with the pause sign

    Examples:
      | this fails              |
      | abandoning the job      |
      | choosing other folders  |
      | reading the catalog     |

  @ui
  Scenario: A paused job after opening chidori again
    Given a job was paused when I quit chidori
    When I open chidori
    Then the icon looks as usual
    When I resume indexing
    Then the bar shows how much of the rest is done

  @ui
  Scenario Outline: The job is over
    Given the bar shows how far indexing is
    When <this happens>
    Then the icon looks as usual again

    Examples:
      | this happens                     |
      | indexing is done                 |
      | indexing stops unexpectedly      |
      | I abandon the paused job         |

  @ui
  Scenario Outline: Another job after an earlier one
    Given an earlier job <ended>
    When I start another one
    Then the bar begins anew

    Examples:
      | ended                                  |
      | is paused, and the new one replaces it |
      | was over just a moment ago             |

  @ui
  Scenario Outline: Other work leaves the icon alone
    When chidori <works>
    Then the icon in the Dock looks as usual

    Examples:
      | works                |
      | checks for changes   |
      | backs up the catalog |

  @ui
  Scenario: I can see the bar everywhere
    Given the Dock is light or dark and has its smallest size
    Then I can tell the bar from the icon, and how full it is
    And I can tell a paused job from a running one without any color
