Feature: Thumbnail cache storage adapters
  Thumbnail bytes live in immutable sharded files written atomically, while a
  separate disposable cache index tracks item, spec/edit versions, size and
  access time for LRU eviction.

  @filesystem
  Scenario: Thumbnail files round-trip atomically and corrupt files are misses
    Given a thumbnail file store and a cache key
    When I write valid JPEG thumbnail bytes
    Then reading the key returns the same bytes at its sharded path
    When the stored file is structurally corrupt, empty or oversized
    Then reading treats it as a cache miss and removes the corrupt file
    And removing a missing key is a no-op

  @persistence
  Scenario: The cache index stores version fields and batches access updates
    Given a thumbnail cache index database
    When I upsert cache entries
    Then entries can be read back with key, item ID, spec, edit version, size and last access
    And totalBytes sums the entry sizes
    And touching several keys updates their last-access time in one batch
    And removing keys deletes those rows

  @persistence
  Scenario: The cache size stays correct with another copy of the app
    Given an existing thumbnail cache used by two copies of the app
    When either copy adds, replaces or removes thumbnails
    Then both copies see the same cache size
    And one copy waits while the other removes a file and its entry

  @persistence
  Scenario: Reading a corrupt cache index row fails with a typed error
    Given a stored thumbnail row with malformed version fields
    When I read that row
    Then it fails with invalid stored data

  @persistence
  Scenario: An unreadable entry doesn't stop the cleanup
    Given the least recently used entry of the cache can't be read
    When the cache is over its limit
    Then the unreadable entry is removed
    And the oldest thumbnails are still removed to stay within the limit
