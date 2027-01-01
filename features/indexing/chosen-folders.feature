Feature: New folders inside chosen folders
  Choosing a folder to index also covers what is added to it later. chidori
  indexes new folders inside it by itself, but never one I didn't choose.

  @persistence
  Scenario: Choosing a folder covers the folders inside it
    Given folders "A", "A/B" and "C"
    When I choose to index "A"
    Then "A" and "A/B" are chosen, and "C" is not
    And a folder found inside "A" later is chosen too
    And one found inside "C" is not

  @persistence
  Scenario Outline: A folder that was missing when I chose the one above it is indexed later
    Given a folder "A/B" that is missing
    When I choose to index "A"
    Then "A/B" is chosen too, but nothing looks for its files yet
    When "A/B" is there again <when>
    Then it is indexed without my doing anything

    Examples:
      | when                        |
      | while "A" is being indexed  |
      | after that                  |

  @ui
  Scenario Outline: A folder added inside a chosen folder is indexed by itself
    Given an indexed folder
    And a new folder with photos appears inside it on the NAS
    When <chidori notices it>
    Then the new folder and everything inside it are indexed without my doing anything
    And I see the progress and can pause it, as with any indexing

    Examples:
      | chidori notices it       |
      | I open the indexed folder |
      | a scheduled rescan runs  |

  @persistence
  Scenario: Only folders that still need their first indexing are indexed by themselves
    Given chosen folders that were never completely indexed
    And one of them couldn't be read, and one is missing
    And others were completely indexed before, or were never chosen
    When chidori looks for new folders to index
    Then it leaves out the failed and the missing folder and everything inside them
    And it leaves out the folders that were indexed before
    And it leaves out the folders I never chose

  @services
  Scenario: Folders inside a folder that couldn't be read wait for me
    Given a new folder inside a chosen one that can't be read
    When chidori tried to index it once
    Then neither it nor anything inside it is tried again by itself

  @services
  Scenario Outline: A folder I never chose stays not indexed
    Given a folder that I never chose
    When it is found <how>
    Then it is still not indexed, and none of its files is read

    Examples:
      | how                                          |
      | by listing the folder above it               |
      | again after it was missing                   |
      | while chidori indexes the folder above it by itself |

  @services
  Scenario: Abandoned folders aren't indexed again by themselves
    Given chidori is indexing a new folder by itself
    When I pause and abandon that
    Then the folder isn't indexed again by itself
    And neither is a new folder inside it
    But I can still choose to index it

  @persistence
  Scenario: Abandoning keeps the folders that were finished chosen
    Given a paused job with one finished folder and others that were started, failed, missing or never reached
    When I abandon it
    Then only the finished folder is still chosen

  @persistence
  Scenario Outline: My own indexing is never replaced or resumed
    Given indexing that I started is <status>
    And a new folder inside a chosen folder
    When chidori looks for new folders to index
    Then my indexing stays as it is
    And the new folder waits until it is done

    Examples:
      | status  |
      | queued  |
      | running |
      | paused  |

  @ui
  Scenario Outline: My own indexing goes first
    Given chidori's own indexing of new folders is <status>
    When I index another folder
    Then my folder is indexed first
    And the new folders are indexed afterwards, also those that were only partly indexed

    Examples:
      | status              |
      | queued              |
      | paused              |
      | cut off by a crash  |

  @ui
  Scenario: Automatic indexing that waits offers everything else too
    Given chidori's own indexing of new folders is queued or paused
    When I look at the toolbar and the details
    Then I can resume or abandon it
    And I can choose other folders to index, check for changes or retry failed folders
    And the photos keep their place

  @ui
  Scenario: Paused indexing doesn't keep folders from being checked
    Given indexing is paused
    When I open an indexed folder, or a scheduled rescan runs
    Then I see what changed in it
    And indexing stays paused

  @services
  Scenario Outline: Checking for changes doesn't replace reindexing
    Given reindexing folders that were completely indexed before is paused
    When <chidori checks for changes>
    Then the folders that were still to be reindexed keep waiting
    And other folders are checked
    When I resume indexing
    Then every file in the waiting folders is read again

    Examples:
      | chidori checks for changes                       |
      | a scheduled rescan runs                          |
      | I open the folder above one that is there again  |

  @ui
  Scenario Outline: Automatic indexing only ends messages about the NAS
    Given a message from earlier says that <problem>
    When chidori has indexed a new folder by itself
    Then the message is <result>

    Examples:
      | problem                                       | result      |
      | the volume disconnected                       | gone        |
      | the folder I chose isn't in the root folder   | still there |

  @ui
  Scenario: Nothing starts without the NAS
    Given a new folder inside a chosen one is waiting to be indexed
    When I open a folder while the NAS is disconnected
    Then no indexing is queued
