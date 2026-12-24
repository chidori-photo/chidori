Feature: User-set thumbnail cache cap
  The local thumbnail cache size limit can be adjusted in Settings, persists
  across launches, and lowering it starts trimming the cache at once.

  @ui
  Scenario: Default cache limit
    Given no saved thumbnail cache setting
    Then the limit is 2 GB with a 1.5 GB low-water mark
    And the limit can be chosen between 256 MB and 64 GB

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

  @ui
  Scenario: The limit can't be changed
    When I choose another limit and that fails
    Then I read why in the settings, and VoiceOver says it each time
