Feature: Thumbnail service
  The ThumbnailService actor serves cached thumbnails and schedules missing
  ones on demand, visible cells before prefetch, with bounded concurrency,
  shared in-flight jobs, cancellation, batched access updates and LRU eviction.

  @services
  Scenario: A cache hit is served without generation and updates access in batches
    Given a cached thumbnail for a request
    When the cell asks for that thumbnail
    Then the cached bytes are returned without running the generator
    And access timestamps are batched until the batch size or an explicit flush

  @services
  Scenario: Two requests for the same item share one in-flight generation
    Given the generator is slow for one thumbnail
    When two cells request the same item at the same time
    Then the generator runs once
    And both cells receive the same thumbnail bytes
    And the thumbnail is written to the file store and cache index once

  @services
  Scenario: Generation concurrency is bounded and visible cells go first
    Given at most two generations can run at once
    And visible jobs occupy both places
    When a prefetch and another visible request wait for a place
    Then the visible request starts before the prefetch request
    And the number of active generations never exceeds two

  @services
  Scenario: A photo I see loads before photos loaded ahead
    Given thumbnails of photos I don't see yet are waiting to be loaded ahead
    When a photo is requested ahead and comes into view at the same moment
    Then its thumbnail is loaded before the ones loaded ahead
    And it waits its turn behind the photos I already see

  @services
  Scenario: After a jump, what I see comes first
    Given I scroll past many photos, and the NAS still reads some of them
    And others wait to be loaded ahead
    When I jump far down
    Then whenever such a read ends, a thumbnail in view is next, in the order I came to see them

  @services
  Scenario: Cancelling a waiting or active request cancels unused work
    Given a queued prefetch request and an active request
    When the cell cancels its request
    Then a queued job is never generated
    And an active job is cancelled when no waiter remains
    And cancelling one waiter of a shared job does not cancel the other waiter

  @services
  Scenario: The cache stays within its limit while I scroll
    Given the thumbnail cache is full
    When I scroll through photos I haven't seen before
    Then their thumbnails appear without waiting for a long cleanup
    And the thumbnails I haven't looked at for longest are removed a few at a time
    And the cache never grows past its limit by more than one small batch

  @services
  Scenario: A large cache doesn't slow down new thumbnails
    Given the cache holds a million thumbnails and is below its limit
    When I open a folder I haven't seen before
    Then its thumbnails appear as fast as with an empty cache
    And no cached thumbnail is removed

  @services
  Scenario: A cached file that can't be deleted doesn't hide new thumbnails
    Given the thumbnail cache is full and one old file can't be deleted
    When I scroll through photos I haven't seen before
    Then every new thumbnail appears
    And the other old thumbnails are still removed to stay within the limit

  @services
  Scenario: Cached thumbnails appear even if the cache can't note their use
    Given the cache can't save when thumbnails were last shown
    When I scroll through photos with cached thumbnails
    Then every thumbnail appears
    And the most recent uses are saved once saving works again

  @services
  Scenario: A new thumbnail appears even if it can't be cached
    Given the cache can't store new thumbnails
    When I open a photo folder I haven't seen before
    Then every thumbnail appears
    And no uncounted file is left in the cache

  @services
  Scenario: Unsupported media and invalid generator output fail cleanly
    Given an unsupported media kind
    When I request its thumbnail
    Then it fails as unsupported without calling the generator or cache
    And invalid generator bytes fail as invalid thumbnail data without caching

  @services
  Scenario: Thumbnails load again after the NAS stopped answering
    Given the NAS stopped answering while thumbnails were loading
    And I scrolled on, so that I don't see those photos anymore
    When the NAS answers again
    Then the thumbnails I see now load without waiting for the old ones

  @services
  Scenario: Scrolling while the NAS doesn't answer stays safe
    Given the NAS doesn't answer
    When I scroll through many photos
    Then the number of reads still waiting for the NAS stays limited
    And a thumbnail that takes too long is shown as unavailable
    And the rest of chidori doesn't wait

  @services
  Scenario: Thumbnails wait for a slow NAS after chidori starts
    Given the NAS needs a while to answer for the first time
    When I open a folder
    Then its thumbnails load once the NAS answers, instead of being unavailable

  @services @ui
  Scenario Outline: Photos I have seen before don't need the NAS
    Given the thumbnail of a photo is in the cache
    And <problem>
    When the photo comes into view
    Then its thumbnail appears at once, without asking where the NAS is mounted

    Examples:
      | problem                                          |
      | the NAS stopped answering                        |
      | the NAS hasn't answered since I started chidori  |
      | the volume isn't mounted                         |

  @ui
  Scenario: A photo I haven't seen before waits for the NAS
    Given the thumbnails of two photos aren't in the cache, and the NAS doesn't answer
    When both photos come into view, and I scroll away from one of them
    And the NAS answers again
    Then the thumbnail of the photo in view is made
    And the other photo is never read

  @services
  Scenario: Thumbnails in view get ready first
    Given many thumbnails arrive at once, some of them of photos I don't see yet
    When chidori prepares their pictures
    Then it prepares only a few at a time, and those in view first
    And it leaves out photos that I have scrolled away from
    And what counts is what I see when the next one is chosen, not when it was loaded
    And no thumbnail is prepared twice because its photo came into view

  @services
  Scenario: A thumbnail keeps its colors and its orientation
    Given a photo with colors beyond sRGB, taken upright
    When I look at its thumbnail
    Then it is upright and has the photo's colors

  @services
  Scenario: Short memory doesn't cost a good thumbnail
    Given the Mac has no memory left to prepare a thumbnail
    When its photo comes into view
    Then its file stays in the cache and isn't made again from the photo on the NAS

  @services @ui
  Scenario Outline: A damaged thumbnail is made again
    Given the cached thumbnail of a photo is damaged
    When the photo comes into view
    Then chidori makes its thumbnail again, once
    And <result>

    Examples:
      | result                                                                        |
      | the photo shows the new thumbnail                                             |
      | if that is damaged too, the photo is unavailable, and VoiceOver says the same |

  @services
  Scenario: Another photo with the same size and date is in the place of an old one
    Given I have seen the thumbnail of a photo
    When a photo with the same size and modification time takes its place, and chidori noticed that
    Then I see the thumbnail of the new photo

  @services
  Scenario: Another photo takes the place while the thumbnail is still being made
    Given the thumbnail of a photo is being made
    When a photo with the same size and modification time takes its place, and chidori notices that
    Then the thumbnail is made once more, and I see the new photo without doing anything
    And neither of the two is kept, so it is made again the next time it is needed

  @services
  Scenario: Another photo takes the place while the thumbnail still waits to be made
    Given the thumbnail of a photo waits for its turn
    When a photo with the same size and modification time takes its place, and chidori notices that
    Then it is made once, and I see the new photo without doing anything
    And it isn't kept, so it is made again the next time it is needed

  @services @persistence
  Scenario Outline: A labeled photo goes missing before its thumbnail is made
    Given the thumbnail of a labeled photo is <progress>
    When another photo with the same size and modification time takes its place
    And chidori notices that before it counts the labeled photo as missing
    Then the missing labeled photo doesn't get the thumbnail of the other photo

    Examples:
      | progress             |
      | being made           |
      | waiting for its turn |

  @services
  Scenario: A third photo takes the place while the thumbnail is made once more
    Given another photo took a photo's place while its thumbnail was being made
    When a third one takes that place while the thumbnail is made once more
    Then it isn't made a third time for this request, and what was made isn't kept
    And the next one who asks for it gets the third photo
