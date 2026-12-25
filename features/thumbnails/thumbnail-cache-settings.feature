Feature: User-set thumbnail cache cap
  The local thumbnail cache size limit can be adjusted in Settings, persists
  across launches, and lowering it starts trimming the cache at once.

  @ui
  Scenario: Default cache limit
    Given no saved thumbnail cache setting
    Then the limit is 2 GB with a 1.5 GB low-water mark
    And I can choose 1, 2, 4, 16 or 64 GB

  @ui
  Scenario: A limit that is no longer offered stays
    Given I chose 512 MB as the limit before
    When I open the settings
    Then the limit is still 512 MB, and shown as chosen
    And I can choose one of the others instead

  @ui
  Scenario: Saving a limit persists across launches
    When the user changes the thumbnail cache limit
    Then the new limit is saved and applied to the local thumbnail cache

  @ui
  Scenario: A larger saved limit is kept at launch
    Given I saved a cache limit above the default
    And the cache holds more than the default limit
    When I open the app
    Then none of my cached thumbnails are removed

  @ui
  Scenario: Changing the limit while the app opens
    Given the app is still opening
    When I choose another cache limit in Settings
    Then the new limit applies once the app is open
    And if I change it more than once, the last choice applies

  @services
  Scenario: Lowering the limit removes the oldest thumbnails
    Given the cache holds more than the limit I'm about to choose
    When I choose a lower limit
    Then the thumbnails I haven't looked at for longest are removed
    And I can keep browsing cached thumbnails during the cleanup
    And new thumbnails don't wait for removals of their own

  @services
  Scenario: Raising the limit again stops the cleanup
    Given a lower limit is still removing thumbnails
    When I choose a higher limit
    Then no more thumbnails are removed

  @services @ui
  Scenario: How much space thumbnails use
    Given the cache holds 1.2 GB of thumbnails and its limit is 2 GB
    When I open the settings
    Then I read "1.2 GB of 2 GB used"
    And I read what more space brings, and what a lower limit does

  @ui
  Scenario: The space used can't be read for a moment
    Given I read in the settings how much space thumbnails use
    When another copy of chidori locks the index of the cache
    Then I still read the last number, and not that the cache can't be used
    And I read the right number when I open the settings again later

  @services @ui
  Scenario: The space after I choose a lower limit
    Given the cache holds more than the limit I'm about to choose
    When I choose a lower limit
    Then I read that thumbnails are being removed
    And once that is done, I read how much space they use now

  @ui
  Scenario: I'm asked before the cache is emptied
    When I choose Empty Cache… in the settings
    Then chidori asks first, and says that my photos, labels and keywords aren't touched
    And Escape cancels, and Return empties nothing

  @services @ui
  Scenario: Emptying the cache
    Given the cache holds thumbnails, and photos are in view
    When I choose Empty Cache… and confirm
    Then all cached thumbnails are removed in the background
    And the thumbnails in view stay as they are
    And VoiceOver says when it is done, and I read that no space is used

  @services
  Scenario: Browsing while the cache is emptied
    Given chidori is removing all thumbnails
    When I scroll through photos
    Then their thumbnails appear without waiting until all are removed
    And a thumbnail made meanwhile is either cached and counted, or neither
    And another limit applies, but doesn't stop the emptying

  @services
  Scenario: Emptying the cache is cut short
    Given chidori is removing all thumbnails
    When I quit before that is done, or a thumbnail can't be deleted
    Then the thumbnails that are left still appear and count toward the limit
    And those that are gone don't count anymore
    And I can empty the cache again

  @ui
  Scenario: The cache can't be emptied
    When I empty the cache and that fails
    Then I read why in the settings, and VoiceOver says it

  @ui
  Scenario: The limit can't be changed
    When I choose another limit and that fails
    Then I read why in the settings, and VoiceOver says it each time
