Feature: A volume that doesn't answer
  A NAS can stall while its volume stays mounted. chidori says so, and checks by itself
  until it answers again. Only the connection check decides it, and it is not the same as a
  volume that is away.

  @ui
  Scenario: The NAS stops answering while I browse
    Given the library's volume is mounted, and the NAS doesn't answer
    When a connection check fails
    Then I see that the volume doesn't answer, and that chidori tries again by itself
    And the thumbnails that failed say that the NAS is away
    When the NAS answers again and I do nothing
    Then that is gone, and the photos in view load
    And no further connection check is made

  @ui
  Scenario: chidori opens while the NAS doesn't answer
    Given nobody knows yet whether the volume is mounted
    Then I see that the volume doesn't answer, and not that I have to connect it

  @ui
  Scenario: I choose folders to index while nobody knows whether the volume is mounted
    Given chidori has just opened while the NAS doesn't answer
    When I choose folders to index
    Then I see that the volume doesn't answer, and not that it isn't mounted

  @ui
  Scenario: The message has no buttons
    Given the volume doesn't answer
    Then one message says so, and it has neither Dismiss nor Connect

  @ui
  Scenario: What failed because of it says nothing beside that message
    Given the volume doesn't answer
    When a check for changes, an index job, opening a folder in the tree or opening a photo fails because of it
    Then no message about that stands beside the one about the volume
    When the NAS answers again
    Then there is no message about the check, the folder or the photo, and one about the index job

  @ui
  Scenario: No message asks to connect a volume that is mounted
    Given the volume is mounted
    Then a message about a disconnect doesn't ask to connect it

  @ui
  Scenario: One photo that takes too long says nothing about the volume
    Given a photo whose thumbnail takes too long while the NAS answers
    Then the volume is shown as available

  @ui
  Scenario: An index job finds out that the NAS doesn't answer
    Given the NAS stops answering while my folders are being indexed
    Then I see that the volume doesn't answer

  @ui
  Scenario: Nothing is checked while nothing is wrong
    Given the library is open and everything answers
    When the Mac wakes from sleep
    Then no connection check is made

  @ui
  Scenario: chidori checks less and less often
    Given the volume doesn't answer
    Then chidori checks again after 3, 6, 12, 24 and 48 seconds, and then once a minute

  @ui
  Scenario: After the Mac slept, the next check comes soon
    Given the volume doesn't answer, and the next check is a long way off
    When the Mac wakes from sleep
    Then the next check comes 3 seconds later

  @ui
  Scenario: An answer to a check from before the Mac slept isn't believed
    Given a connection check began, and the Mac slept before it ended
    When it finds no answer
    Then the volume is not shown as not answering because of it
    And chidori checks again 3 seconds later

  @ui
  Scenario: A check that never ends doesn't lead to a second one
    Given a connection check that never ends
    When more photos fail, the Mac wakes and macOS reports a volume
    Then no second check is made

  @ui
  Scenario: The volume goes away, or comes back, while a check is running
    Given a connection check is running
    When the volume is unmounted
    Then no more connection checks are made after it
    But if the volume was mounted again before the check ended without an answer
    Then it isn't believed, and chidori checks again at once

  @ui
  Scenario: A check finds that the NAS answers after all
    Given an index job or a check said that the volume disconnected
    When the connection check passes
    Then the volume is shown as available, and no further connection check is made

  @ui
  Scenario: Scheduled checks wait for the NAS
    Given the volume doesn't answer
    When a check for changes is due
    Then it doesn't start
    When the NAS answers again
    Then it starts the next time chidori looks whether one is due

  @ui
  Scenario: A NAS that answers now and then
    Given the NAS answered again less than a minute ago
    When one connection check fails
    Then the volume is still shown as available
    When the next one fails too
    Then I see that the volume doesn't answer

  @ui
  Scenario: The volume is unmounted while it doesn't answer
    Given the volume doesn't answer
    When it is unmounted
    Then I see that it is unavailable, and no more connection checks are made
    When it is mounted again
    Then a connection check is made at once

  @ui
  Scenario: The volume is unmounted before a check has failed
    Given a thumbnail took too long, and the connection check hasn't ended
    When the volume is unmounted
    Then the thumbnail says that the NAS is away, and not that it took too long

  @ui
  Scenario: Only an index job or a check noticed, and then the volume is unmounted
    Given an index job or a check for changes found that the NAS doesn't answer
    When the volume is unmounted and then mounted again
    Then a connection check is made at once

  @ui
  Scenario: The volume is unmounted and mounted again before chidori looks
    Given the volume doesn't answer, and the next check is still waiting
    When it is unmounted and mounted again at once
    Then a connection check is made at once

  @ui
  Scenario: I open a folder while the volume doesn't answer
    Given the volume doesn't answer
    When I open an indexed folder
    Then no check of it starts, and no message about a check comes up
    When the NAS answers again
    Then the folder is checked, unless an index job runs or folders are being chosen or added then, which leaves it to scheduled checks

  @ui
  Scenario: I open a folder right after the launch, and the NAS answers before chidori knows that the volume is mounted
    Given nobody knows yet whether the volume is mounted
    When I open an indexed folder, and the NAS answers
    Then the folder is checked

  @ui
  Scenario: The folder can't be checked again once the NAS answers
    Given a check of the open folder lost the volume, and a connection check failed
    When the NAS answers again while an index job runs, or after I have left the folder
    Then there is no message about that check

  @ui
  Scenario: The check of the folder fails too once the NAS answers
    Given a check of the open folder lost the volume
    When the NAS answers again, but the folder still can't be read
    Then the message about the check stays
    And if I had dismissed it, it doesn't come back

  @ui
  Scenario: A message about a check that I dismissed, and no check of the folder follows
    Given I dismissed the message about a check that lost the volume, and left the folder
    When the NAS answers again, and a check that starts by itself loses the volume
    Then the message doesn't come back

  @ui
  Scenario: I close the window while the volume doesn't answer
    Given the volume doesn't answer
    When I close the window
    Then chidori goes on checking until the NAS answers
