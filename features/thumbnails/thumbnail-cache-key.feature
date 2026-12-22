Feature: Thumbnail cache keys and eviction policy
  Thumbnails are immutable, content-addressed cache entries. The key hashes
  the render spec version, file identity and edit version; the cache evicts
  least recently used entries back under its low threshold when over capacity.

  @domain
  Scenario: Thumbnail keys are deterministic and sharded by their hash
    Given a render spec and a media file identity
    When I derive a thumbnail cache key
    Then the same inputs always produce the same key
    And the path is sharded under thumbs/<first two>/<next two>/<key>.jpg

  @domain
  Scenario: File, path, edit and spec changes produce new cache keys
    Given a thumbnail cache key
    When the file size, modification time or volume changes
    Then a different cache key is produced
    When the canonical path, edit version or render spec changes
    Then a different cache key is produced
    And NFC, NFD and case-only spellings of the same path share one key

  @domain
  Scenario: Invalid thumbnail specs, keys, cache entries and budgets are rejected
    Given malformed thumbnail inputs
    When I build the value object or eviction policy
    Then a typed thumbnail validation error is returned

  @domain
  Scenario: LRU eviction runs only over the high threshold and stops at the low threshold
    Given cache entries with sizes and last access times
    When the total cache size is at or below the high threshold
    Then nothing is evicted
    When the total exceeds the high threshold
    Then least recently accessed entries are evicted in small batches until the total is at or below the low threshold
    And ties are broken deterministically by key
