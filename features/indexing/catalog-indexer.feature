Feature: Resumable catalog indexing
  The indexer runs a queued index job against the mounted volume, discovers
  folders and media items in the job's explicit scope, and persists progress so
  an interrupted job can resume without walking completed folders again.

  @services
  Scenario: Indexing everything walks folders and records media kinds
    Given a catalog with a root folder on a mounted volume containing nested folders
    And the root contains junk names, a symlink and a non-regular entry
    And a queued job for the whole root
    When the indexer runs the next job
    Then junk, symlink and non-regular entries are skipped
    And nested folders are registered and indexed
    And photo and video files keep decoded technical metadata
    And a photo or video that cannot be decoded still becomes an unsupported item
    And an unsupported-extension file becomes an unsupported item without decoding
    And the job completes with a report of processed folders and media items

  @services
  Scenario: An explicit scope never walks unselected folders
    Given a catalog with a root and a selected child folder queued for indexing
    And an unselected sibling folder that is not indexed
    When the indexer runs the next job
    Then only the selected subtree folders are listed and indexed
    And the unselected sibling stays not indexed and is never listed

  @services
  Scenario: Indexing is batched, cancellable and resumable
    Given a folder with more regular files than the configured batch size
    When the indexer indexes it
    Then media writes are flushed in bounded batches no larger than the batch size
    And if decoding cancels the job is interrupted
    And unfinished folders without items are not indexed while already indexed folders stay indexed
    And resuming the job processes only unfinished folders and completes it

  @services
  Scenario: Photos keep their order however fast each one is read
    Given a folder with many photos, some of them damaged
    When 16 of them are read at a time and later ones are ready first
    Then the next photo is read as soon as one is ready
    And the photos have the same order and the same random order as when read one by one

  @services
  Scenario: Missing volume or decoder tool fails with a typed error
    Given a queued job whose volume is not mounted
    When the indexer runs the next job
    Then it fails as volume unavailable and leaves the queued job unstarted
    Given a running job whose video decoder reports the probe tool unavailable
    When the indexer runs the next job
    Then it fails as decoder unavailable and leaves the job safely interrupted

  @services
  Scenario: A job left running by a killed process is recovered
    Given a catalog whose job is still running with folders left indexing
    When the indexer runs the next job
    Then the orphaned job is interrupted and resumed from unfinished folders
    And if persisting the interruption fails the indexer reports interruption failed instead of hiding it
