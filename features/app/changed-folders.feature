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
    But it does look up those with a label, rating or keyword as soon as they can be compared, and those in
    folders that may have changed

  @services
  Scenario Outline: Copies that can't be compared yet aren't looked up
    Given a photo with <something> and a copy of it that chidori hasn't compared yet
    And another photo of the same size that has no fingerprint yet
    When <check> runs
    Then neither the photo nor its copy is looked up, because nothing can be decided about them
    But once the other photo was read, the photo is looked up before the copy counts as one

    Examples:
      | something | check                      |
      | a label   | a check of all folders     |
      | a rating  | a check of chosen folders  |
      | a keyword | reading what is left       |

  @services
  Scenario: A labeled photo takes the place of a labeled one that wasn't looked up
    Given a labeled photo that wasn't looked up, because its size has to wait
    When another labeled photo is moved over it, and a copy of that appears elsewhere
    Then the other label goes to neither of the two

  @services
  Scenario Outline: A labeled photo changes after its folder was asked
    Given a labeled photo and a copy of it that can be compared, in folders that say their old times
    When <change> before chidori compares them
    Then its label follows it to the copy

    Examples:
      | change                                                         |
      | the photo is deleted after its folder was asked                |
      | another photo with the same size and time is saved in its place |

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
  Scenario Outline: A place can't be looked up while a label is about to move
    Given a labeled photo was moved over another photo, and a copy of it appeared elsewhere
    When a check looks up the place of that other photo, and <answer>
    Then the label stays with the missing photo until the next check of all folders
    And if that finds the labeled photo there, the label goes to neither of the two

    Examples:
      | answer                                                        |
      | the NAS refuses to say what is there                          |
      | the NAS doesn't say how large the file is                     |

  @services
  Scenario: A place can't be looked up, and a labeled photo has several new copies
    Given a labeled photo was moved over another photo, and two copies of it appeared elsewhere
    When a check can't look up the place of that other photo
    Then the label stays with the missing photo, and both copies stay new
    And if the next check finds the labeled photo there, the label goes to none of the three

  @services
  Scenario: A photo may be gone while a label is about to move
    Given a labeled photo that I moved
    When a check finds nothing in the place of another photo, and the NAS refuses to confirm that
    Then the label stays with the missing photo until the next check, and follows its photo then

  @services
  Scenario: A place that can never be looked up doesn't hold up labels for good
    Given a photo in a place that the NAS always refuses to look up, and a new copy of it
    When I move a labeled photo of another size, and one without a label
    Then the photo without a label is recognized in the first check
    And the label follows its photo in the second one
    And a label that I move after that doesn't wait anymore

  @services
  Scenario Outline: A photo that chidori can't find out about holds up no others of its size for good
    Given a labeled photo that <problem>, and a new copy of it
    When I move another labeled photo of the same size
    Then its label follows it in the second check at the latest
    But the copy stays new, because it can be the first photo

    Examples:
      | problem              |
      | can't be looked up   |
      | can't be read        |

  @services
  Scenario: Many new copies of labeled photos don't wait for good
    Given many labeled photos are gone, and each has several new copies
    And the NAS always refuses to look up the place of another photo
    When a check runs, and I keep opening folders
    Then it gets to its end, and the copies stay new
    When the next check runs in the same way, after one more copy appeared
    Then that one gets to its end too, and all copies are ordinary photos

  @services
  Scenario: A label waits for places that can't be looked up in only one check
    Given a label waited because a place couldn't be looked up
    When the next check can look that one up, but not another one
    Then the label follows its photo

  @services
  Scenario Outline: A label waits again after its photo was found
    Given a label waited because a place couldn't be looked up
    And its photo came back, which <finder> found
    When I move the photo again, and another place can't be looked up
    Then the label waits until the check after that

    Examples:
      | finder                    |
      | a check                   |
      | only opening its folder   |

  @services
  Scenario: A check is stopped right after a label began to wait
    Given a label waits because a place can't be looked up
    When I stop the check, and the next one can't look up that place either
    Then the label still waits in that one, and follows its photo in the one after it

  @services
  Scenario: A place can be looked up again before the check is over
    Given a label waits because a place can't be looked up
    When the same check looks there once more, and the NAS says what is there
    Then the label follows its photo in this check

  @services
  Scenario: A label that waits doesn't have folders asked again and again
    Given a label waits because a place can't be looked up
    When the check compares photos several times
    Then it asks unchanged folders once more only the first time

  @services
  Scenario: The NAS goes away while a label waits for a place
    Given a label waits because a place can't be looked up
    When the NAS goes away, and the check goes on once it is back
    Then the label still waits, because it is the same check
    And also while chidori reads what the check has left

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
