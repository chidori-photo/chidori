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
    And a visible job occupies a slot
    When a prefetch and another visible request wait for a slot
    Then the visible request starts before the prefetch request
    And the number of active generations never exceeds two

  @services
  Scenario: Cancelling a waiting or active request cancels unused work
    Given a queued prefetch request and an active request
    When the cell cancels its request
    Then a queued job is never generated
    And an active job is cancelled when no waiter remains
    And cancelling one waiter of a shared job does not cancel the other waiter

  @services
  Scenario: The cache stays under its budget with LRU eviction
    Given a small high and low water cache budget
    When generating fresh thumbnails exceeds the high-water mark
    Then least recently accessed entries are evicted down to the low-water mark
    And evicted files are removed from the file store and the cache index

  @services
  Scenario: Unsupported media and invalid generator output fail cleanly
    Given an unsupported media kind
    When I request its thumbnail
    Then it fails as unsupported without calling the generator or cache
    And invalid generator bytes fail as invalid thumbnail data without caching
