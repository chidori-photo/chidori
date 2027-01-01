Feature: App startup shell
  The app opens its local catalog before showing the Library workspace.

  @ui
  Scenario: Local catalog opens
    Given no catalog is open yet
    When I launch chidori
    Then the window shows that the local catalog is ready

  @ui
  Scenario: Local catalog cannot be opened
    Given the local catalog folder cannot be created
    When I launch chidori
    Then the window explains what failed and how to recover
    And I can read that to its end, in the smallest window too
    And the app stays open

  @ui
  Scenario: Startup opens the catalog only once
    Given the local catalog has finished opening
    When I close the window and open it again
    Then the catalog is not reopened

  @ui
  Scenario Outline: Opening takes longer than a second
    Given chidori <does this> while it opens
    When that takes longer than a second
    Then the window says "<text>", and VoiceOver says it once
    And that stays until my library is there, also while the library is still being read
    And meanwhile I can move the window, or quit

    Examples:
      | does this                                | text                   |
      | updates a catalog of an older version    | Updating your catalog… |
      | opens a catalog that needs no update     | Opening your library…  |

  @ui
  Scenario: Opening takes less than a second
    When I launch chidori and my library is there within a second
    Then no text appears, and VoiceOver says nothing about opening

  @ui
  Scenario: The text says what chidori does now
    Given chidori has updated my catalog within a second
    When reading the library takes longer
    Then the window says "Opening your library…"

  @ui
  Scenario: An update that begins late
    Given the window already says "Opening your library…"
    When chidori begins to update my catalog
    Then the window says "Updating your catalog…"
    And it doesn't change back after the update

  @ui
  Scenario: The text appears without moving anything
    When the text appears below the spinner
    Then the spinner stays in its place
    And the text fades in, or is there at once with Reduce Motion
