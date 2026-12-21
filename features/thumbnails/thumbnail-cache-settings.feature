Feature: User-set thumbnail cache cap
  The local thumbnail cache size limit can be adjusted in Settings, persists
  across launches, and lowering it trims the cache immediately.

  @ui
  Scenario: Default cache limit
    Given no saved thumbnail cache setting
    Then the limit is 2 GB with a 1.5 GB low-water mark
    And the limit can be chosen between 256 MB and 64 GB

  @ui
  Scenario: Saving a limit persists across launches
    When the user changes the thumbnail cache limit
    Then the new limit is saved and applied to the local thumbnail cache

  @services
  Scenario: Lowering the limit evicts oldest thumbnails immediately
    Given cached thumbnails exceed the new high-water mark
    When the cache budget is lowered
    Then least recently used entries are evicted to the new low-water mark
