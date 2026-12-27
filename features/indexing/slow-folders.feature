Feature: Slow folders are tried once more
  A folder can take longer than the time limit to answer, often because the NAS is busy just
  then. At the end of an index job, chidori tries each of these once more, so that I don't have
  to do it.

  Background:
    Given I index folders, and one of them takes too long to answer
    And the NAS still answers

  @services
  Scenario: A slow folder answers the second time
    When the job is through with all other folders
    Then it tries the slow folder once more
    And if that answers, the folder is indexed with what is in it
    And I never see a message about it

  @services
  Scenario: A slow folder takes too long again
    When it takes too long the second time as well
    Then I see it once among the folders that couldn't be read, with the reason
    And this job doesn't try it again
    But a new one does, for example after Try Again

  @services
  Scenario: Until then, something is left
    When the job goes on with the other folders
    Then the slow folder says that it is waiting to be indexed, not that it couldn't be read
    And it doesn't count among the folders that are done
    And nothing inside it is read before it

  @services
  Scenario: Several slow folders
    Given more folders take too long, also one inside a slow folder
    Then each is tried once more, one after the other

  @services
  Scenario Outline: Folders with another reason aren't tried again
    Given a folder can't be read because <reason>
    Then the job tries it only once

    Examples:
      | reason                          |
      | I have no permission to open it |
      | it is damaged                   |

  @services
  Scenario: A slow folder keeps what it has
    Given the slow folder was indexed before and its photos have labels
    When it takes too long once or twice
    Then no photo and no folder is shown as missing, and the labels stay

  @services
  Scenario: Many slow folders in a row pause indexing
    Given five folders in a row take too long
    Then indexing pauses, and none of them is shown as a problem yet
    When I resume it
    Then the other folders come first, and then the five once more
    And if all five take too long again, indexing pauses again
    But four slow folders at the end don't pause it, although each fails twice

  @services @ui
  Scenario Outline: The job is interrupted before the second try is done
    When <interruption>
    Then the slow folder isn't shown as a folder that couldn't be read
    When I resume indexing
    Then the other folders come first
    And the slow folder is tried once more, not twice

    Examples:
      | interruption                         |
      | I pause indexing                     |
      | I quit chidori, or it crashes        |
      | the NAS stops answering any requests |

  @services
  Scenario: An outage doesn't look like a slow folder
    Given the NAS stops answering while a folder is read
    Then I see that the volume disconnected
    And after resuming, that folder can still take too long once without being a problem

  @services
  Scenario: Abandoning the job
    When I abandon the job while a slow folder waits
    Then the folder is shown as not indexed, and not as a problem
