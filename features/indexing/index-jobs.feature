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

  @services
  Scenario Outline: Work that was stuck on the NAS doesn't disturb the indexing I started since
    Given <earlier work> is stuck reading a file on the NAS
    And I have since <started>
    When the stuck read finally returns or fails
    Then indexing carries on
    And my folders and photos show only what it finds
    And I see no error from the earlier work

    Examples:
      | earlier work                  | started                        |
      | indexing that I paused        | resumed indexing               |
      | indexing that I paused        | started indexing other folders |
      | checking a folder for changes | started indexing that folder   |

  @services
  Scenario: Checking a folder for changes doesn't stop indexing
    Given my folders are being indexed
    When a folder that is already indexed is checked for changes
    Then the check is refused and the folder stays indexed
    And indexing carries on

  @persistence
  Scenario: Stored jobs with invalid folder references are treated as corrupt
    Given a catalog whose stored job references a missing folder
    When I read the active job
    Then it is rejected as invalid stored data
