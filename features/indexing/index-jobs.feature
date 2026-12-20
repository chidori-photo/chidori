Feature: Persisted resumable index jobs
  Choosing an explicit index scope queues one resumable job. Only one job is
  active at a time, and interrupting or resuming keeps folder coverage honest.

  @persistence
  Scenario: Choosing a scope queues a job for only that scope
    Given a catalog with a root folder and folders "A" and "B" that are not indexed
    When I choose to index "A"
    Then a queued job records that scope
    And "A" is indexing
    And "B" remains not indexed
    And choosing another scope is rejected while the job is active

  @persistence
  Scenario: Interrupting a running job marks only its in-progress folders stale
    Given a running job for the whole root
    And folder "A" is indexed
    And folders "B" and "C" are indexing
    When I interrupt the job
    Then the job is interrupted
    And "A" remains indexed
    And "B" and "C" are stale

  @persistence
  Scenario: Resuming an interrupted job returns stale and newly discovered covered folders to indexing
    Given an interrupted job for a selected folder
    And a newly discovered descendant of the selected folder is not indexed
    When I start the next job
    Then the same job is running
    And the stale and newly discovered covered folders are indexing

  @persistence
  Scenario: Completing a job requires every covered folder to be indexed
    Given a running job for "A"
    When a covered folder is not indexed
    Then completing the job is rejected
    When every covered folder is indexed
    Then the job completes and no job is active

  @persistence
  Scenario: Stored jobs with invalid folder references are treated as corrupt
    Given a catalog whose stored job references a missing folder
    When I read the active job
    Then it is rejected as invalid stored data
