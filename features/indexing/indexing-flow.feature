Feature: Start and control indexing
  After adding the root folder, the user chooses an explicit scope and can
  watch coverage while indexing runs in the background.

  @ui
  Scenario: Index everything starts a background job
    Given a catalog with a root folder and no index job
    When the user chooses Index Everything
    Then a queued job covers the whole root
    And indexing runs off the main thread while the window stays responsive
    And the progress panel shows indexed, indexing and not-indexed folders
    And the panel explains when coverage is partial or complete

  @ui
  Scenario: Choose folders to index first
    Given a catalog with a root folder on an SMB volume
    When the user chooses one or more subfolders inside the root to index first
    Then those folders and their descendants are queued without indexing the rest
    And the catalog reports partial coverage

  @ui
  Scenario: Choosing folders is the suggested way to start
    Given a catalog with a root folder and nothing indexed
    When I look at what I can do next
    Then choosing folders is suggested
    And indexing the whole library is in a menu

  @ui
  Scenario: Choosing folders starts in my library
    Given my root folder is on a mounted volume
    When I choose folders to index
    Then the folder picker opens in my root folder
    And folders outside it can't be chosen

  @ui
  Scenario: The chosen folder that is indexed first opens
    Given nothing is indexed yet
    When I choose two folders to index
    Then the one that is indexed first opens
    And its photos appear while indexing runs
    But a folder I opened in the meantime stays open

  @ui
  Scenario: Reading the whole library asks first
    Given a catalog with a root folder
    When I choose to index the whole library
    Then I'm told that it can take a day or more, and that I can pause it
    And nothing is indexed until I confirm

  @ui
  Scenario: Remaining folders can be indexed without redoing indexed folders
    Given some folders are already indexed and others are not indexed or stale
    When the user chooses Index Remaining
    Then only not-indexed and stale folders start indexing
    And already indexed folders are left alone
    And the catalog no longer reports partial coverage when they finish

  @ui
  Scenario: Pausing indexing leaves resumable partial coverage
    Given an index job is running
    When the user pauses indexing
    Then indexing stops, and folders it never reached are shown as not indexed
    And the panel offers Resume Indexing and Abandon Indexing

  @ui
  Scenario: Failed folders are shown and can be retried
    Given indexing finished, but one folder couldn't be read
    Then the panel shows that folder and why it couldn't be read
    When I choose Retry Failed Folders
    Then only that folder is read again
    And once it is indexed, the panel no longer shows it

  @ui
  Scenario: Many bad folders in a row pause indexing
    Given five folders in a row couldn't be read
    Then I see that indexing paused because of them
    And I can resume to continue with the other folders

  @persistence
  Scenario: Browsing doesn't wait for indexing
    Given chidori is saving photos it has just indexed
    When I open a folder
    Then I see its contents at once, as they were last saved

  @ui
  Scenario: Abandoning a paused job
    Given indexing is paused
    When I choose Abandon Indexing and confirm it
    Then what is already indexed stays
    And I can index another folder

  @ui
  Scenario: An unavailable volume is reported instead of hanging
    Given the root volume is not mounted
    When the user starts indexing
    Then the job is not started
    And the panel explains how to mount the volume and try again
