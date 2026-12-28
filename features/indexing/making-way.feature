Feature: Indexing makes way for what I am waiting for
  Everything chidori reads from the NAS shares one connection. So index jobs, checks for changes
  and fingerprints wait while I wait for thumbnails in view or for the photo in Loupe view.

  @services @ui
  Scenario Outline: Work in the background waits while I wait
    Given chidori is about to read files for <work>
    When I wait for <what>
    Then it starts no new read, and those in progress just end
    And it goes on a moment after I have all that I was waiting for

    Examples:
      | work                         | what                    |
      | an index job                 | a thumbnail in view     |
      | a check for changes          | a thumbnail in view     |
      | fingerprints of new labels   | a thumbnail in view     |
      | an index job                 | the photo in Loupe view |

  @services @ui
  Scenario: Only what I see counts
    Given thumbnails and large photos are being loaded ahead
    Then indexing goes on
    When one of them comes into view
    Then indexing makes way
    When I scroll away from it, or it can't be loaded
    Then indexing goes on, also while it is still loaded ahead

  @services @ui
  Scenario: Indexing doesn't slip in while I scroll on
    Given thumbnails in view are being loaded, and indexing makes way
    When I scroll until other photos are in view, before the thumbnails are there
    Then no new read of the index job starts in between

  @services
  Scenario: Indexing always gets on
    Given I scroll for minutes, or something I wait for is stuck
    When a read of an index job has made way for two seconds
    Then it goes ahead, one read at a time
    And indexing ends, with the same result as without me

  @services
  Scenario: A check that reads several photos at once gets no larger share while I wait
    Given a check that is reading 8 photos at once
    When I wait for thumbnails in view for a long time
    Then these 8 just end
    And after that, the check reads one photo every two seconds, as if it never read more than one
    When I have all thumbnails
    Then it reads 8 at once again

  @services
  Scenario: Making way isn't an outage
    Given a read of an index job makes way for longer than a read may take
    Then no folder or photo is shown as too slow, unavailable or missing
    And the job isn't interrupted
    And I can pause it at once
