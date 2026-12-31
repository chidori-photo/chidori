Feature: Scheduled rescans
  Scheduled rescans pick up renames, missing files and new items across all
  indexed folders. They start by themselves while chidori is open, and also come
  due while it is closed.

  @ui
  Scenario: Scheduled rescan picks up renamed and missing files
    Given an indexed folder with cached fingerprints
    And one file is renamed and another disappears outside chidori
    When I rescan indexed folders for scheduled work
    Then the renamed file keeps its item identity
    And the disappeared file is shown as missing

  @ui
  Scenario: Scheduled rescan finds deleted folders and those that are back
    Given indexed folders, one of them with a subfolder
    When that folder is deleted outside chidori and a scheduled rescan runs
    Then the folder and its subfolder are shown as missing
    And the other folders are still checked
    When the folder is back and a scheduled rescan runs
    Then it is shown as indexed again with its photos
    And that works even if the folder above it isn't rescanned

  @services
  Scenario: Scheduled rescan updates a folder I opened during an outage
    Given an indexed folder that I opened while the NAS was disconnected
    And it is still shown as indexed
    When the NAS is back and a scheduled rescan runs
    Then the folder is shown with its current photos

  @services
  Scenario: A folder that couldn't be read is tried again by every scheduled rescan
    Given a folder that was indexed before and couldn't be read by an index job of mine
    When it still can't be read and a scheduled rescan runs
    Then it is shown as failed as before
    When it can be read again and a scheduled rescan runs
    Then it is indexed with its current photos, and no longer shown as failed
    But a folder that failed before it was ever completely indexed isn't read

  @services
  Scenario: Reading the fingerprints that are left keeps the reason why a folder couldn't be read
    Given a folder that was indexed before and couldn't be read by an index job of mine
    When chidori reads the fingerprints that are left
    Then it leaves out the photos in that folder
    And the folder is shown as failed as before

  @services @ui
  Scenario: Folders are checked when I open chidori, and every 4 hours
    Given all folders were checked for changes
    When I open chidori again, however soon
    Then a check starts soon, but after the first photos
    And the next one starts 4 hours later if chidori stays open

  @services @ui
  Scenario Outline: The saved time decides when a check is due
    Given <catalog>
    When I open chidori
    Then <result>

    Examples:
      | catalog                                                            | result                      |
      | a new catalog that was never checked                               | one check starts soon       |
      | a catalog from a backup, whose last check was more than a day ago  | one check starts soon       |
      | a check that ended because I quit chidori                          | one check starts soon       |
      | a check a moment ago, and a NAS that has another mount path        | one check starts soon       |

  @ui
  Scenario: A due check waits until indexing is done
    Given a check is due while an index job runs
    Then the check starts within minutes after the job has ended

  @services @ui
  Scenario: A due check waits for the NAS
    Given the NAS is away when a check is due, or goes away during a check
    When the NAS is back
    Then a check starts within minutes, not hours later

  @services
  Scenario Outline: A check looks at every folder, however many photos need a fingerprint
    Given more <photos> than one check may hash
    And a photo that was deleted from the last folder
    When all folders are checked for changes
    Then the deleted photo is shown as missing

    Examples:
      | photos                          |
      | photos without fingerprints     |
      | labeled photos without them     |
      | new files                       |

  @services
  Scenario Outline: A check that was interrupted goes on with the folders it didn't reach
    Given a check of all folders that ended early because <reason>
    When the next one starts by itself
    Then it looks only at the folders that the first one didn't reach
    And 4 hours later, all folders are checked again

    Examples:
      | reason              |
      | I quit chidori      |
      | the NAS went away   |

  @services @ui
  Scenario: The fingerprints that are left are read after a check
    Given more photos without fingerprints than one check may hash
    When all folders were checked for changes
    Then chidori reads those photos a few minutes later, and looks at no folder for that
    And that goes on, up to the hashing limit each time, until every photo has a fingerprint
    And between two of these times there is only a moment, not minutes
    But the next check of all folders comes first

  @services
  Scenario Outline: A check reads several photos at once
    Given many <photos>
    When a check reads them
    Then it reads 8 at once, and the next one as soon as one is done

    Examples:
      | photos                                      |
      | labeled photos without a fingerprint        |
      | other photos without a fingerprint          |
      | new photos in a folder                      |
      | new photos once the limit is used up        |
      | labeled twins in a folder                   |
      | labeled twins that an earlier check left    |
      | twins of a labeled photo that is gone       |

  @services
  Scenario: Reading several photos at once changes nothing about the result
    Given a library with moved, replaced, copied and new photos, some with labels
    And some of them can't be read, change while they are read, or are the last before the NAS goes away
    When a check reads 8 photos at once
    Then it has read the same photos and saved the same as if it had read one after the other
    And it hashed exactly as many files as its limit allows, if there were enough

  @services
  Scenario Outline: A check that reads several photos at once ends early
    Given a check that is reading 8 labeled photos
    When <something ends it>
    Then the check ends, and no photo is missing or counts as unreadable
    And the fingerprints that it has saved are kept
    And the next check reads the other photos

    Examples:
      | something ends it         |
      | I stop it                 |
      | the NAS goes away         |
      | the NAS stops answering   |

  @services
  Scenario: A photo that takes long to read wastes few other reads
    Given a check that waits for a photo that takes long to read
    When it reads others meanwhile
    Then it reads no more than 64, counting that one, before it has saved the first
    And if I stop it, no more than these are read again

  @services
  Scenario: A check doesn't look for more photos while the NAS may be gone
    Given a check that is looking up 8 labeled twins
    When some of them can't be looked up
    Then it looks up no others until the NAS is known to answer
    But if the NAS answers, it goes on, and only those photos stay undecided

  @services
  Scenario: A photo that takes long to read doesn't hold up the folder I open
    Given a check that has read many photos, but still waits for the one before them
    When that one is there, and I open a folder while the check saves all of them
    Then the folder doesn't wait until all are saved

  @services
  Scenario: Fingerprints that a label waits for are read first
    Given many photos without fingerprints
    And one of them has the same size as a labeled photo that is missing
    When chidori reads the fingerprints that are left
    Then it reads that photo before the others
    And the label follows if it is the same photo

  @services
  Scenario: Photos that can be copies get their fingerprints before the rest
    Given many photos without fingerprints
    And some of them have the same size and dimensions as another photo
    When chidori reads the fingerprints that are left
    Then it first reads the photos with a label or keywords, and those that a label waits for
    And then all that have the same size and dimensions as another one
    And then the rest, with photos that share only their size
    And it does so as well if that takes several checks

  @services
  Scenario: A photo that can be a copy of one with a fingerprint is read before the rest
    Given a photo that has a fingerprint
    And new photos in another folder, one of them with the same size and dimensions
    When chidori reads the fingerprints that are left
    Then it reads that one first

  @services
  Scenario: Opening folders doesn't keep chidori from reading the photos that are left
    Given a large library in which chidori looks for photos that can be copies
    When I open one folder after the other, and each time chidori makes way
    Then it goes on where it was, and not from the beginning
    And after the photos that can be copies, it reads the rest

  @services
  Scenario: A check of all folders doesn't wait until chidori has looked for copies
    Given chidori looks for photos that can be copies
    When a check of all folders is due
    Then chidori stops looking for them, and that check starts

  @services
  Scenario: A check recognizes a moved photo that I have seen in its new folder
    Given a photo that was moved to another folder, next to other new photos
    And I opened that folder, which reads no fingerprints, and quit chidori
    When all folders are checked for changes
    Then the moved photo keeps its item, and the other photos are read later

  @ui
  Scenario: The window says when photos are only read
    Given new photos without fingerprints, and folders that were checked in the last hours
    When chidori reads these photos
    Then the details say so, and not that folders are being checked
    And Stop Reading Photos takes the place of Stop Checking
    And Check for Changes stays available

  @services
  Scenario: Newly indexed photos get their fingerprints soon
    Given all folders were checked for changes in the last hours
    When I index more folders
    Then the photos in them are read within minutes, also if I reopen chidori first
    And moved photos in them get their color labels back
    And all folders are checked again 4 hours after the last time

  @services
  Scenario Outline: A moved photo gets its label back soon after I open its new folder
    Given a labeled photo that I moved to another folder, and many photos without fingerprints
    And <situation>
    When I open the new folder, and then the old one
    Then the photo has its label back within minutes, without Check for Changes
    And before chidori reads photos of other sizes or looks at other folders
    And I see that at once, while chidori goes on

    Examples:
      | situation                                                                      |
      | all folders were checked within the last day                                   |
      | no check of all folders has ever finished                                      |
      | a check of all folders is running and has looked at the new folder already     |

  @services
  Scenario: A labeled photo that replaced another one gets its label back soon
    Given two labeled photos, one of which I moved to the place of the other
    When I open the folder it is in now
    Then it has its label back within minutes
    And the label of the other one stays with the missing photo

  @services
  Scenario: Opening another folder doesn't put off the label
    Given chidori reads the new photos of a folder that I opened
    When I open another folder meanwhile
    Then it reads them first once it goes on

  @services
  Scenario: The new photos of an opened folder are more than one check may hash
    Given a check that has reached its hashing limit
    When I open a folder with a moved photo
    Then the next check begins with that photo

  @services
  Scenario: Many photos of the same size don't hold up everything else
    Given more than 1,000 photos without fingerprints that all have the same size
    And a labeled photo without a fingerprint
    When I move another labeled photo of that size to another folder and open that
    Then the next check reads the first labeled photo before them
    And the moved photo has its label back once all photos of its size are read

  @services
  Scenario: Many photos that no check reads don't put off a label
    Given a folder whose first indexing failed, with more than 1,000 photos of the same size
    When I move a labeled photo of that size to another folder and open that
    Then the next check begins with the moved photo, which has its label back

  @services
  Scenario Outline: Opening a folder starts no check
    Given <situation>
    When I open the folder
    Then no check starts because of that

    Examples:
      | situation                                                             |
      | a folder in which nothing changed                                     |
      | a folder from which photos are only missing                           |
      | a folder with a missing photo that is back                            |
      | a folder with a new photo, within a day after I chose Stop Checking   |
      | a folder with a new photo, after I chose Stop Reading Photos          |

  @services
  Scenario: Many new photos get their fingerprints without waiting for the next check
    Given a new folder with more photos than one check may hash
    And some of them can't be read
    When reading them reaches the hashing limit
    Then it matches what it has read, and goes on with the rest a moment later
    And that goes on until every photo that can be read has a fingerprint

  @services
  Scenario Outline: New photos that can't be read don't start checks again and again
    Given <new photos>
    When chidori stays open for a week
    Then they are tried once soon, and then once after each check of all folders
    And if I reopen chidori, they are tried once more

    Examples:
      | new photos                                       |
      | a new photo that can't be read                   |
      | a new folder that can't be read anymore          |

  @services
  Scenario Outline: Reading the fingerprints that are left makes way like any check
    Given chidori reads fingerprints that are left
    When <interruption>
    Then <result>

    Examples:
      | interruption                   | result                                       |
      | I open a folder                | it waits, and then goes on                   |
      | I start an index job           | it waits, and then goes on                   |
      | the NAS goes away              | it goes on minutes after the NAS is back     |
      | an index job starts by itself  | it waits, and then goes on                   |
      | I choose Check for Changes     | that starts at once, and it goes on later    |
      | a check of all folders is due  | that starts at once, and it goes on later    |

  @services
  Scenario: Stopping the reading doesn't put off a check of all folders
    Given chidori reads fingerprints that are left
    When I choose Stop Reading Photos
    Then no photos are read by themselves until all folders were checked again
    But that check starts when it is due
    And if I reopen chidori, it goes on reading soon

  @services
  Scenario: Stopping the reading right after it reached the hashing limit
    Given chidori has just reached its hashing limit and would go on reading a moment later
    When I choose Stop Reading Photos
    Then it doesn't go on until all folders were checked again
    But if I chose Stop Checking for a check of folders that was just over, it goes on

  @services
  Scenario Outline: Reading that ended early doesn't go on a moment later
    Given chidori reads fingerprints that are left
    When it ends because <reason>
    Then chidori looks only minutes later whether there is something to read

    Examples:
      | reason              |
      | I stopped it        |
      | the NAS went away   |

  @services
  Scenario: A check gets done although I open chidori only briefly each day
    Given a check of all folders that takes longer than a week, because I quit chidori again and again
    When it has looked at every folder since it began
    Then it is finished, and the fingerprints that are left are read
    And the next check looks at all folders again

  @services
  Scenario: New photos that wait for a paused index job are left to it
    Given a paused index job that still has to read a folder again
    Then the new photos in that folder aren't read

  @services
  Scenario: A Mac clock that was set back starts one check
    Given all folders were checked for changes
    When the clock of the Mac is set back
    Then one check starts
    And the next one starts 4 hours later

  @services
  Scenario: After Stop Checking, chidori leaves me alone for a day
    Given a check that started by itself
    When I choose Stop Checking
    Then no other check starts by itself for a day, not even for new photos
    But if I reopen chidori, a check starts soon, because this one is still due

  @ui
  Scenario Outline: A check leaves the button for the index alone
    Given <selected>
    When chidori starts to check for changes by itself, or I choose Check for Changes
    Then the toolbar still has <button>
    And Stop Checking is in the toolbar's menu and in the details

    Examples:
      | selected                                                  | button                  |
      | something I selected is left to index                     | Index Folder            |
      | what I selected is indexed, but other folders aren't      | Choose Folders…         |
      | the whole library is indexed                              | no button for the index |

  @ui
  Scenario: The details say what is being checked
    When all indexed folders are checked for changes
    Then the details say so, and the line below the folder's name stays about the folder
    But when only the folder I opened is checked, they don't mention others

  @ui
  Scenario: A NAS that keeps disconnecting doesn't repeat its message
    Given a check that lost the NAS and says so
    Then the message stays while the window refreshes and further checks fail
    And VoiceOver doesn't read it again
    When I dismiss it
    Then checks that start by themselves don't bring it back
    But Check for Changes does if it fails
    And after a check got through, the next outage is shown again

  @services @ui
  Scenario: A check that can't work isn't repeated all the time
    Given a check that fails although the NAS is there
    Then the window says so
    And the next check starts by itself a day later

  @services @ui
  Scenario Outline: A check without the tool for videos still checks everything else
    Given the tool for videos is missing
    And <videos> in one folder, and a photo deleted from another
    When all folders are checked for changes
    Then the deleted photo is shown as missing
    And the videos are shown as unsupported files
    And the window says once, at the end of the check, that the tool is missing
    When the tool is back and the next check of all folders runs
    Then the videos are shown with their details

    Examples:
      | videos                                      |
      | new videos                                  |
      | changed videos                              |
      | videos that couldn't be read earlier either |

  @services
  Scenario: Without the tool for videos, a check goes on after the hashing limit as usual
    Given the tool for videos is missing
    When a check that found a new video reaches its hashing limit
    Then the fingerprints that are left are read a few minutes later

  @services
  Scenario: A scheduled rescan hashes at most 50,000 files and saves when it ran
    Given an indexed folder with more than 50,000 new files
    When a scheduled rescan finishes
    Then 50,000 files have fingerprints
    And the remaining files still have no fingerprint
    And the time of the scheduled rescan is saved for the volume

  @services @ui
  Scenario: I can stop a scheduled rescan without marking folders stale
    Given two indexed folders with files lacking fingerprints
    When a scheduled rescan hashes the first folder and I stop it while it is hashing the second
    Then both folders stay indexed
    And the hashes it already made are kept

  @services
  Scenario: The hashing limit counts all folders together
    Given three indexed folders with new files
    When a scheduled rescan reaches its hashing limit in the second folder
    Then it still finds the new files in the third one
    And the time of the scheduled rescan is saved for the volume

  @services
  Scenario: A scheduled rescan that loses the connection saves no rescan time
    Given indexed folders with new files
    When the NAS disconnects during a scheduled rescan
    Then no time is saved for the scheduled rescan

  @services
  Scenario: A stopped scheduled rescan saves no rescan time
    Given an indexed folder with a new file
    When a scheduled rescan is stopped while it is hashing
    Then the folder stays indexed
    And no time is saved for the scheduled rescan

  @services @ui
  Scenario: Starting an index job during a scheduled rescan takes effect within one folder
    Given indexed folders with files lacking fingerprints and a folder that is not indexed
    When a scheduled rescan is hashing and I start indexing the unindexed folder
    Then the folder is indexed without waiting for the scheduled rescan to finish

  @services @ui
  Scenario: Opening a folder during a scheduled rescan shows its changes within one folder
    Given indexed folders with files lacking fingerprints
    And another indexed folder got a new file outside chidori
    When a scheduled rescan is hashing and I open that folder
    Then the folder shows the new file without waiting for the scheduled rescan to finish

  @services @ui
  Scenario Outline: A check that I interrupted goes on by itself
    Given indexed folders that are being checked for changes
    When I <interruption>
    Then the check waits until that is done
    And then goes on with the folders it didn't reach
    And hashes no more files than an uninterrupted check would

    Examples:
      | interruption         |
      | open a folder        |
      | start an index job   |

  @services
  Scenario: Clicking through folders neither restarts the check each time nor holds it up forever
    Given a check that waits because I opened a folder
    When I keep opening folders
    Then the check goes on once I pause
    And if I don't pause, it goes on after a while anyway

  @services @ui
  Scenario: I can stop a check that waits to go on
    Given a check that waits because I opened a folder or an index job runs
    Then the details say that folders are being checked, or that this continues after indexing
    When I choose Stop Checking
    Then the check doesn't go on
    And no time is saved for the scheduled rescan

  @services @ui
  Scenario: A check that lost the volume while it waited ends
    Given a check that waits because I opened a folder
    When the volume becomes unavailable and the check goes on
    Then the check ends and says that the volume is unavailable

  @services @ui
  Scenario: Moved photos that a check recognizes at its start are shown at once
    Given a moved photo with a color label that an earlier check didn't get to compare
    And no folder seems to have changed since
    And I selected the photo in its new folder
    When all folders are checked for changes
    Then the photo is still selected and has its earlier color label
    And I can label it while the check goes on

  @services @ui
  Scenario: A moved photo gets its label back once the changed folders were listed
    Given a moved photo with a color label that an earlier check didn't get to compare
    And its old folder seems to have changed since
    And I selected the photo in its new folder
    When all folders are checked for changes
    Then the photo has no color label until the folders that seem changed were listed
    But then it is still selected and has its earlier color label
    And I can label it while the check goes on with the other folders

  @services @ui
  Scenario: What a check found doesn't hold up the folder I open
    Given a check that has already found changes
    When I open a folder
    Then that folder is checked right away
    And afterwards the folder tree and the open folder show what the check found

  @ui
  Scenario: A check that finds nothing doesn't disturb me
    Given an open indexed folder with no changes on disk
    When all folders are checked for changes
    Then my selection, scroll position and loaded thumbnails stay as they are
    And thumbnails that failed earlier can load again

  @ui
  Scenario: Only the folder I opened last is checked
    Given indexed folders that are being checked for changes
    When I open two folders in quick succession
    Then only the second one is checked right away

  @ui
  Scenario: An index action that can't start anymore says why
    Given indexed folders that are being checked for changes
    When I start indexing, but something else starts first
    Then a message says that chidori is busy

  @services @ui
  Scenario: Choosing folders to index doesn't interrupt the check
    Given indexed folders that are being checked for changes
    When I open the folder picker and cancel it
    Then the check was not interrupted

  @services
  Scenario: Scheduled rescan checks folders that were checked longest ago first
    Given two indexed folders, one checked before the other
    When a scheduled rescan runs
    Then the folder checked longest ago is checked first

  @ui
  Scenario: My selection stays on a photo that was recognized
    Given a photo that was moved to another folder
    And I opened that folder and selected the photo there
    When a check of all folders finds out that it is the moved photo
    Then the photo is still selected
    And it has the color label it had before

  @services @ui
  Scenario Outline: Check for Changes begins with the folder I see
    Given an open folder that was checked last
    And Show Photos in Subfolders is <switch>
    When I choose Check for Changes
    Then the open folder is looked at first
    And its subfolders come <when>

    Examples:
      | switch | when                              |
      | on     | right after it                    |
      | off    | in their turn with all the others |
