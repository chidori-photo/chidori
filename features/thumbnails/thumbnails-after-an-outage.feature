Feature: Thumbnails after an outage
  A thumbnail that couldn't be loaded because the NAS was away loads by itself once the
  connection check passes again. One that failed because of its photo stays as it is.

  @ui
  Scenario: Thumbnails load by themselves once the volume is back
    Given thumbnails that are loaded, and others that failed while the volume was gone
    When the volume is mounted again and I do nothing
    Then the failed thumbnails in view load
    And those out of view load when I scroll to them
    And the loaded ones stay as they are, and so do my selection and scroll position

  @ui
  Scenario: The volume is mounted again, but the NAS doesn't answer yet
    Given thumbnails failed while the volume was gone
    When the volume is mounted again, but the connection check fails
    Then no thumbnail is asked for again
    When a later connection check passes
    Then the thumbnails in view load

  @ui
  Scenario: The NAS doesn't answer for a while, but the volume stays mounted
    Given the volume is shown as available all the time
    And thumbnails failed because the NAS didn't answer, some of them after I scrolled on
    When the NAS answers again and I do nothing
    Then the thumbnails in view load

  @ui
  Scenario: macOS reports neither that the volume is gone nor that it is back
    Given thumbnails failed while the volume was gone
    Then I see that the volume is unavailable
    When it is mounted again and I do nothing
    Then the thumbnails in view load
    And I see that the volume is available

  @ui
  Scenario: A damaged photo isn't read again after an outage
    Given a photo whose thumbnail failed although the NAS answered
    When the volume goes away and comes back
    Then the thumbnails that failed meanwhile load
    And the damaged photo isn't asked for again

  @ui
  Scenario: A photo that takes too long is tried once more
    Given a photo whose thumbnail took too long
    And the connection check passes, so nobody knows whether the NAS was away
    Then its thumbnail is asked for once more
    And if that takes too long as well, it stays unavailable
