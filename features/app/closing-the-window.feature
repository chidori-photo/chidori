Feature: chidori works without its window
  Indexing, checks for changes and backups can take hours. They belong to chidori
  and not to the window that shows them.

  @ui
  Scenario: Checks and backups need no window
    Given chidori is open without any window
    When a check for changes and the daily backup are due
    Then both are made

  @ui
  Scenario: I close the window during a check
    Given a check for changes is running
    When I close the window
    Then the check goes on to its end
    When I open the window again
    Then nothing starts a second time

  @ui
  Scenario Outline: chidori works as fast when nobody can see it
    Given chidori <works>
    Then macOS doesn't slow it down, whether or not its window can be seen
    But the Mac still goes to sleep by itself
    When that is done or fails, I pause or stop it, or the NAS goes away
    Then chidori counts as idle again, unless something else is still going on

    Examples:
      | works                  |
      | indexes folders        |
      | checks for changes     |
      | backs up the catalog   |

  @ui
  Scenario: I close the window
    When I close the window with its red button or ⌘W
    Then chidori stays open, with its icon in the Dock
    And ⌘Q quits it

  @ui
  Scenario Outline: I open the window again
    Given I closed the window
    When I <do this>
    Then the window is back, and there is never a second one

    Examples:
      | do this                                                     |
      | click on chidori in the Dock, also while Settings are open  |
      | open chidori again, such as from Applications               |
      | choose it in the Window menu                                |
      | quit chidori and open it                                    |

  @ui
  Scenario: Everything is where I left it
    Given I opened a folder, set a filter, selected photos and scrolled
    When I close the window and open it again
    Then the folder, the filter and the selected photos are the same
    And the grid and the filmstrip show the same photos in the same place
    And a photo that was large still is
    And the window has the same size and place
    And I can still undo my last change

  @ui
  Scenario Outline: The filmstrip and the grid are never empty while there are photos
    Given macOS lost track of which ones the <view> has in view
    When <this happens>
    Then I see the photos in the <view> at the place where it is

    Examples:
      | view      | this happens                                   |
      | filmstrip | the window comes back after I minimized it     |
      | filmstrip | I choose another photo                         |
      | grid      | the window comes back after I minimized it     |
      | grid      | I scroll                                       |

  @ui
  Scenario: Thumbnails wait for the window
    Given some thumbnails are there, and others are still loading
    When I close the window
    Then chidori stops loading them and frees their memory
    When I open the window again
    Then the thumbnails in view are loaded

  @ui
  Scenario: What fits an open smart collection waits for the window
    Given a smart collection is open
    When I close the window, and folders are indexed or labels change
    Then chidori doesn't look for what fits, and ends a search that is running
    When I open the window again
    Then it looks once, but only if something changed since the last time

  @ui
  Scenario: Something fails while the window is closed
    Given I closed the window
    When something fails that the window would tell me
    Then VoiceOver says nothing yet
    When I open the window again
    Then I read the message, and VoiceOver says it once
    But it doesn't repeat what it said before I closed the window

  @ui
  Scenario Outline: VoiceOver has already said it without the window
    Given I closed the window
    When <this happens>
    Then VoiceOver says so at once
    When I open the window again
    Then it doesn't say so a second time
    But it says what else has failed meanwhile

    Examples:
      | this happens                                              |
      | I choose a backup folder in Settings that can't be used   |
      | the catalog is found damaged while Settings are open      |
      | a backup fails that I started in the menu or in Settings  |
      | I turn on the copies to iCloud Drive and that fails       |

  @ui
  Scenario: The menu bar without the window
    Given I closed the window
    When I open the menus
    Then what is about the photos, the folders or the window is gray
    But I can still check for changes, pause, resume or stop, and back up now
    And Index Details opens the window and then the details
    And VoiceOver says at once whether the backup worked
    And keys such as the arrows belong to the Settings window
    When I open the window again
    Then its keys work at once
