Feature: Changed folders
  A check of all folders asks each one when something in it was last created, deleted, renamed or moved. It
  lists only those that seem changed, and a part of the others. So what changed outside chidori is found
  within minutes, and everything else within a week.

  @services
  Scenario: Only changed folders are listed
    Given all folders were checked, and nothing changed in most of them
    When a photo is added to one folder outside chidori and a check runs
    Then only that folder is listed, and the photo appears
    And once nothing changes there for five minutes, the next checks leave it out

  @domain @services
  Scenario Outline: A folder that may have changed is listed
    Given a folder that <answer>
    When a check runs
    Then the folder is listed

    Examples:
      | answer                                              |
      | says a later time than when it was listed last      |
      | says an earlier time than when it was listed last   |
      | was never listed by a check that kept its time      |
      | doesn't say its time                                |
      | can't be asked                                      |
      | says a time in the future                           |
      | couldn't be read before                             |

  @domain @services
  Scenario: Every folder is listed within a week
    Given nothing seems to change in any folder
    When checks run for a week
    Then each lists those folders that were listed longest ago
    And every folder was listed once
    But after a long break, a check lists no more than the part of one day

  @services
  Scenario: A photo that is overwritten in place
    Given another photo was saved in place of one, and its folder still says the old time
    When the next check runs
    Then it doesn't have to notice that
    But it is noticed within a week, or when I open or check the folder

  @services
  Scenario Outline: A change isn't lost at a bad moment
    Given a check that <moment>
    When a photo is added to a folder just then
    Then the photo appears after the next check at the latest

    Examples:
      | moment                                                         |
      | has just asked the folder for its time                         |
      | has just listed the folder                                     |
      | gets an old listing from the Mac's cache, but the new time     |
      | gets both the old listing and the old time from the Mac's cache |

  @services
  Scenario: A folder's time never makes anything missing
    Given folders that can't be asked for their times, or seem to be gone
    When a check runs
    Then nothing in them is shown as missing, unless it is gone when chidori looks for it

  @services
  Scenario: The NAS goes away while the folders are asked
    When the NAS goes away during that
    Then the check ends, and no folder or photo is shown as missing or changed

  @services
  Scenario: Something in a folder couldn't be decided
    Given a new photo that couldn't be read
    When the next check runs
    Then the folder is listed again, although it didn't change

  @services
  Scenario: Changes appear before the rest is checked
    Given a labeled photo that I moved to another folder outside chidori
    When a check has listed the folders that seem changed
    Then the photo appears in its new folder with its label
    And the other folders come after that, and photos without a fingerprint last

  @services
  Scenario: 16 folders are asked at once
    When a check asks many folders for their times
    Then it asks 16 at once

  @services
  Scenario: Photos in unchanged folders aren't looked up one by one
    Given 30,000 copies that chidori hasn't compared yet, in folders that say their old times
    When a check of all folders runs
    Then it looks up none of them
    But it does look up those with a label, rating or keyword, and those in folders that may have changed

  @services
  Scenario Outline: A photo changes its place after its folder was asked
    Given a check that has just asked a folder for its time
    When <change>
    Then no label, rating or keyword is ever on another photo after the next checks
    And a photo that moved is recognized

    Examples:
      | change                                                  |
      | a photo in it is moved to another folder                |
      | a labeled photo changes places with one in it           |
      | a photo in it is overwritten in place                   |
      | the folder is renamed                                   |

  @services
  Scenario: A labeled photo takes the place of one that wasn't looked up
    Given a check that hasn't looked up a photo, because its folder said its old time
    When a labeled photo is moved over that one, and a copy of it appears elsewhere
    Then the label goes to neither of the two, because nobody can tell which one was moved

  @services
  Scenario: The Mac still says the old time of a folder
    Given a check that hasn't looked up a photo, because its folder said its old time
    When a labeled photo is moved over that one, and a copy of it appears elsewhere
    And the Mac goes on saying the folder's old time for some seconds
    Then the check waits until that is over before a label moves
    And the label goes to neither of the two
    But if I open a folder meanwhile, that doesn't wait

  @services
  Scenario: Another labeled photo moves right before a label follows its photo
    Given a check that asks folders once more, because a label is about to follow its photo
    When another labeled photo is moved over one in a folder that was just asked, and a copy of it appears elsewhere
    Then the first label follows its photo
    But the second label goes to neither of the two

  @services
  Scenario: Photos keep leaving a folder while a label waits
    Given a check that asks a folder once more, because a label is about to follow its photo
    When another computer keeps deleting photos from that folder
    Then the label follows its photo all the same

  @services
  Scenario: A labeled photo takes the place of any photo in a folder that is asked once more
    Given a check that asks a folder once more, because it hasn't looked up a photo in it
    When a labeled photo was moved over another photo in that folder, and a copy of it appeared elsewhere
    Then the label goes to neither of the two

  @services
  Scenario: A copy is in a changed folder that isn't listed yet
    Given a check that knows that a folder has changed and hasn't listed it yet
    When a labeled photo was moved over another labeled one, and a copy of it is in that folder
    Then the label goes to neither of the two

  @services
  Scenario: A label waits until the changed folders are listed
    Given a photo with a label and one without that moved, and I opened their old and their new folder
    When the next check begins
    Then the photo without a label is recognized at once
    And the label follows its photo once the changed folders were listed, before the other folders are
    And also if one of them can't be read or is gone, and after an interruption

  @services
  Scenario: Labeled twins are read every day
    Given two labeled photos with the same size and time in folders that say their old times
    When they change places outside chidori
    Then their labels are in the right places after the daily check
    And the checks in between don't read them

  @services
  Scenario: A folder's time never costs a label
    Given a library in which photos and folders move, and times that are old, late, wrong or in the future
    When checks run at any moment
    Then every label, rating and keyword stays with its photo
    And after a week of checks, one that lists every folder finds nothing new

  @domain @services
  Scenario: Moving a folder doesn't need a listing of the whole library
    Given all other folders were asked during the last two days and didn't change
    And the folder itself was listed during the last day
    Then its details can say that it is safe to move
    But if the folder itself was only asked, Check Now is needed first
