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
  Scenario: Pausing shows only folders with results as stale
    Given a running job for the whole root
    And folder "A" is indexed
    And "B" was indexed before and is indexed again
    And "C" was never indexed
    When I pause the job
    Then "A" remains indexed
    And "B" is stale
    And "C" is not indexed

  @persistence
  Scenario: Resuming a paused job indexes its unfinished and newly discovered folders
    Given a paused job for a selected folder
    And a newly discovered descendant of the selected folder is not indexed
    When I resume the job
    Then the unfinished and newly discovered folders are indexing

  @persistence
  Scenario: A job completes when none of its folders is still being indexed
    Given a running job for "A"
    When a folder of the job is still being indexed
    Then the job can't complete
    When every folder of the job is indexed or couldn't be read
    Then the job completes and no job is active

  @services
  Scenario: One folder is finished before the next begins
    Given folders with several levels of folders inside them
    And some of them are known already, others not yet
    When I index everything, or some of them
    Then each folder is indexed with everything inside it before the one below it in the folder tree
    And folders next to each other are indexed in the order of the tree

  @services
  Scenario: The order stays the same after a pause
    Given indexing is paused
    When I resume it
    Then it goes on in the folder it was paused in
    And then with the next ones in the same order
    And no folder that is already indexed is read again

  @services
  Scenario: A video that was being read when I paused isn't taken for a damaged one
    Given indexing is reading a video
    When I pause it
    Then the video isn't shown as an unsupported file
    When I resume it
    Then the video is indexed with its details, such as its length
    And the same holds for a check for changes that ends while it reads a new video

  @services
  Scenario: Bad folders don't keep the others from being indexed
    Given one folder I have no permission for, one damaged folder and one that was just deleted
    And no photo has been indexed yet
    When I index everything
    Then every other folder is indexed and indexing completes
    And I see which three folders couldn't be read, and why
    And those that were never indexed are shown as not indexed

  @services
  Scenario: Nothing inside a bad folder is read until I try it again
    Given a folder that couldn't be read, with known folders inside it
    When indexing continues, or I pause and resume it
    Then nothing inside that folder is read
    When I retry the failed folders
    Then the folder and what was skipped inside it are indexed

  @services
  Scenario: Many bad folders in a row pause indexing once
    Given six folders in a row that can't be read
    When I index everything
    Then indexing pauses after the fifth
    When I resume indexing
    Then the other folders are indexed and indexing completes
    And I see all six folders that couldn't be read

  @services
  Scenario Outline: A problem that isn't about one folder pauses indexing
    Given <problem>
    When I index everything
    Then indexing pauses and no folder is shown as failed
    When the problem is solved and I resume indexing
    Then indexing completes

    Examples:
      | problem                        |
      | the Mac's disk is full         |
      | the tool for videos is missing |

  @services
  Scenario: A folder found while indexing is indexed even if I already saw it
    Given the folder list shows a folder that isn't indexed
    When indexing its parent finds it
    Then that folder is indexed too

  @services
  Scenario: Abandoning a job makes room for another
    Given a queued or paused job
    When I abandon it
    Then what it has already indexed stays
    And its other folders are shown as after pausing
    And I can index other folders
    But a job that is running can't be abandoned

  @persistence
  Scenario: Missing folders are left out
    Given a folder that is missing from the NAS
    When I index everything
    Then the missing folder is not indexed and doesn't count as remaining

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

  @persistence
  Scenario: Damaged folder data stops a job from starting, but doesn't hide its progress
    Given a queued job for one folder
    And the catalog's data about another folder is damaged
    When I look at the progress
    Then I still see the job
    But starting the job is refused as invalid stored data

  @persistence
  Scenario Outline: A label doesn't wait while an index job changes many folders
    Given an index job for thousands of folders
    When I set a label while the job <changes>
    Then the label is saved after a few hundred folders at most, not once all of them are changed

    Examples:
      | changes                          |
      | is queued                        |
      | starts                           |
      | pauses                           |
      | goes on                          |
      | ends                             |
      | is abandoned                     |
      | is queued by chidori itself      |
      | makes way for one that I started |

  @persistence
  Scenario Outline: chidori quits while an index job changes many folders
    Given an index job for thousands of folders
    When chidori quits while the job <changes>, and only some of the folders are changed
    And I open chidori again and <go on>
    Then every folder is as if chidori hadn't quit

    Examples:
      | changes      | go on                |
      | is queued    | start it             |
      | goes on      | go on with it        |
      | pauses       | see it paused        |
      | is abandoned | abandon it once more |

  @persistence
  Scenario: Going on with a job that was only partly abandoned
    Given chidori quit while I abandoned a job, and only some of the folders are changed
    When I open chidori again and go on with the job instead
    Then all its folders are indexed, and chosen as before

  @persistence
  Scenario: A folder goes missing while an index job goes on
    Given an index job for thousands of folders
    When one of them is marked as missing before its turn
    Then it stays missing, with its color label, and isn't indexed

  @persistence
  Scenario: Damaged folder data is noticed before a job changes anything
    Given an index job for thousands of folders
    And the catalog's data about one folder is damaged
    When the job is queued, starts, pauses, ends or is abandoned
    Then that is refused as invalid stored data
    And no folder has changed
