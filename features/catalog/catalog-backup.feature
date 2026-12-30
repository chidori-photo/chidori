Feature: Catalog backups
  My labels are only in the catalog on this Mac. chidori copies it to the NAS
  every day, so that a broken disk doesn't lose them. It can also put a copy into
  iCloud Drive, in case the Mac and the NAS are lost together. Each has a switch.

  @services @ui
  Scenario: I choose the backup folder
    Given a library on the NAS
    When I choose a folder on the NAS in the Settings window
    Then a backup is made there at once
    And the Settings window shows the folder, also after I open chidori again

  @services @ui
  Scenario: I haven't chosen a backup folder yet
    When I use chidori without choosing a backup folder or turning on iCloud Drive
    Then no backup is made
    And the details say that my keywords, color labels and everything else in the catalog aren't backed up, and lets me choose a folder
    And the Settings window says the same

  @services @ui
  Scenario: I choose a folder that can't hold backups
    When I choose a folder on this Mac, a whole share, or a folder inside my library
    Then I am told why it can't be used
    And the backup folder stays the one it was
    And warnings about missing backups are still shown

  @services
  Scenario: The backup folder is on another share than my library
    Given the share with my library isn't connected
    But the share with the backup folder is
    When a backup is due
    Then it is made

  @services @filesystem @ui
  Scenario: The backup folder is gone
    Given I renamed or moved the backup folder on the NAS
    When a backup is due
    Then I am told that the share is connected but the folder isn't there
    And no folder is created in its place

  @services
  Scenario: A renamed folder of the library isn't an outage
    Given I renamed a large folder of the library on the NAS, and chidori hasn't noticed yet
    When a backup to the same share fails because I may not write there
    Then I am told so, not that the share isn't connected
    And the next attempt comes an hour later

  @services
  Scenario: I choose another backup folder
    Given backups in one folder
    When I choose another folder
    Then a backup is made there at once
    And everything in the first folder stays

  @ui
  Scenario: I choose another backup folder while a backup is made
    Given a backup to one folder is running
    When I choose another folder
    Then a backup is made there as soon as the running one ends
    And I am told that the catalog is backed up only if the chosen folder has a backup

  @domain @services
  Scenario: chidori backs up the catalog every day
    Given a library on the NAS and a backup folder
    When I use chidori for several days without quitting it
    Then there is a new backup for each day in the backup folder
    And only the backups of the five newest days are kept while the catalog doesn't lose any labels, ratings, keywords or smart collections

  @domain @services @ui
  Scenario Outline: I change a lot
    Given the last backup is more than an hour old
    When I <change a lot>
    Then no backup is made as long as I go on
    When I have changed nothing for a few minutes
    Then chidori makes one more backup by itself, in each place that is on
    And the daily one comes a day after it, as after any other backup

    Examples:
      | change a lot                                                                  |
      | give about 500 photos a label, rating or keyword, or take it away, bit by bit |
      | do that to 10,000 photos with one command                                     |
      | undo changes to as many photos                                                |
      | open chidori with another catalog in its place, then with the first one again |

  @domain @persistence
  Scenario Outline: What counts as a change
    When <something changes>
    Then it counts as <how many> of those 500

    Examples:
      | something changes                                                           | how many                             |
      | I change the labels, ratings or keywords of photos, or undo that            | the photos that have others now      |
      | I give red photos a green label, so that there are as many labels as before | the photos that have others now      |
      | I delete a keyword                                                          | the photos that had it, at least one |
      | I rename or move a keyword                                                  | one                                  |
      | I change a smart collection, or a folder for them                           | one                                  |
      | I label a folder, or give a label a name of my own                          | one                                  |
      | chidori indexes folders, or follows photos that I moved on the NAS          | none                                 |

  @services
  Scenario: I change a lot all day long
    When I change hundreds of photos again and again for a whole day, with breaks of a few minutes
    Then there is one more backup an hour at most
    And the last backup of each of the four days before is still there

  @domain @services
  Scenario: Several backups on one day
    Given backups from earlier days
    When there are several on one day, by themselves or because I choose Back Up Now
    Then all of that day are kept until there is one from a later day, and one for each of the four days before
    And from then on only the newest of it is kept
    And a day begins at my midnight, although the names of the backups have the time in UTC
    And the one with the most labels, ratings, keywords and smart collections stays as well
    But the earlier ones of a day are only removed once the new one is there and checked

  @domain @services
  Scenario: The backup after a big mistake
    Given a backup from this morning
    When I give hundreds of photos the wrong label, and chidori makes one more backup because of that
    Then the one from this morning stays until tomorrow's backup, on the NAS and in iCloud Drive
    And I can restore it

  @services
  Scenario: I quit after I have changed a lot
    When I change a lot and quit chidori before the next backup
    Then it is made soon after I open chidori again

  @services
  Scenario: I change a lot while the NAS is away
    Given the backup folder and iCloud Drive are on, and the NAS isn't connected
    When I change a lot
    Then there is one more copy in iCloud Drive
    And the backup on the NAS is made within minutes after the NAS is back

  @services
  Scenario: The NAS was away when a backup was due
    Given the NAS isn't connected and a backup is due
    When the NAS is back
    Then the backup is made within minutes

  @domain @services
  Scenario Outline: The catalog has fewer labels, ratings, keywords and smart collections than before
    Given older backups of a catalog with <before> of them
    And the catalog has <now> now, for example because I started with an empty one
    When chidori makes more than five new backups, on the NAS and in iCloud Drive
    Then besides those of the five newest days, <what stays>

    Examples:
      | before | now | what stays                              |
      | 100    | 0   | the newest of the older backups stays   |
      | 100    | 99  | the newest of the older backups stays   |
      | 1      | 0   | the newest of the older backups stays   |
      | 100    | 100 | no older one stays                      |
      | 100    | 101 | no older one stays                      |

  @domain
  Scenario: The catalog loses labels and keywords again and again
    When I remove many at once several times, or a few are lost every day
    Then besides those of the five newest days, only the newest of those with the most is kept

  @domain @services
  Scenario: A backup from before chidori counted labels and keywords
    Given backups whose names have no number for how much is in them
    When chidori makes more than five new backups
    Then the newest of those without the number stays until I delete it
    And there are never more than seven backups in the folder, besides the earlier ones of today

  @services
  Scenario: I delete my smart collections by mistake
    Given a backup with 30 smart collections
    When I delete them, and change nothing else
    And chidori makes a backup on each of six more days, on the NAS and in iCloud Drive
    Then the backup with the smart collections is still in both places
    But if I add 40 labels after deleting them, it goes like any other, because one number stands for everything

  @domain @persistence
  Scenario: I see how much is in a backup
    When chidori makes a backup
    Then its file name says how much of my work it has, as one number
    And that counts each label of a photo or folder, each rating, each keyword, and each keyword of a photo
    And each smart collection, each folder for them, and each name of my own for a color label

  @services @persistence
  Scenario: I go on labeling during a backup
    When I label photos while the catalog is backed up
    Then every label is saved
    And the backup holds the catalog as it was at one moment

  @services
  Scenario: Restoring a backup
    When I open a backup from the NAS as the catalog
    Then all labels, missing photos and index jobs are there

  @services @filesystem
  Scenario: A backup doesn't finish
    Given earlier backups on the NAS
    When the NAS disconnects or stalls, a disk is full, the copy arrives damaged, or I quit chidori
    Then the earlier backups are unchanged
    And nothing that looks like a backup is incomplete
    And the next backup works

  @services
  Scenario Outline: A copy that isn't as long as it should be is no backup
    Given earlier backups on the NAS
    When <a copy is wrong> while a backup is made
    Then nothing new in the backup folder looks like a backup
    And I am told that <what went wrong>
    And the next backup works

    Examples:
      | a copy is wrong                                                | what went wrong                              |
      | the copy on this Mac ends early                                | the catalog couldn't be copied on this Mac   |
      | that copy and the one on the NAS end early at the same place   | the catalog couldn't be copied on this Mac   |
      | the copy on this Mac is longer than it was, or empty           | the catalog couldn't be copied on this Mac   |
      | the NAS returns less than chidori sent                         | the copy on the NAS was damaged              |

  @services
  Scenario: A canceled backup is no outage
    Given a backup looks for the NAS, or sends or reads back the copy
    When the backup is canceled
    Then chidori doesn't say that the NAS isn't connected
    And what it says about the backup before stays
    And the next backup is made within minutes

  @services
  Scenario Outline: The NAS takes too long to be found
    Given a backup folder, and looking for its share takes longer than a minute
    When chidori looks once more, and <what it finds>
    Then I am told that <what is wrong>

    Examples:
      | what it finds                           | what is wrong                   |
      | the share is there and can be read      | the NAS took too long to answer |
      | the share is there but can't be read    | the share isn't connected       |
      | that takes too long as well             | the share isn't connected       |

  @services @ui
  Scenario: A backup makes way for what I wait for
    Given a backup is sent to the NAS or read back
    When I wait for a thumbnail in view, or for the photo in Loupe view
    Then the backup waits until I have it, but for two seconds at most
    And it sends or reads at most 8 parts before it waits again
    But Show Backups in Finder doesn't wait
    And while nobody waits, the backup is as fast as the NAS and the Mac allow

  @services
  Scenario Outline: I am busy during a whole backup
    Given a backup of a catalog as large as mine, which is sent and read back in 170 parts each
    When I <do something> from its beginning to its end
    Then it takes at most a minute and a half longer than without me
    And the backup is complete and checked as always
    And how long it took, and about how long it still takes, include that time

    Examples:
      | do something                              |
      | scroll without a break                    |
      | go from photo to photo with short breaks  |

  @services
  Scenario: Making way is no problem for a backup
    Given a part of a backup makes way for longer than a part may take
    Then the backup isn't too slow, and the NAS isn't away
    When the backup is canceled meanwhile
    Then it ends at once, and the earlier backups are unchanged

  @services
  Scenario: The catalog is damaged
    When the copy of the catalog doesn't pass its check
    Then nothing is sent to the NAS and I am told

  @services @persistence
  Scenario Outline: The check of a backup finds damage that the short check after a launch misses
    Given <damage> in the catalog
    When a backup is due
    Then none is made, and the earlier ones stay
    And chidori says that the catalog is damaged
    And it still says so after I open it again, until a check that would find the damage passes

    Examples:
      | damage                                                      |
      | an index without some labels, although the photos have them |
      | a keyword of a photo that isn't there                       |

  @services
  Scenario: I quit or cancel while the copy for a backup is checked
    Given the copy of the catalog is being checked, which can take a while
    When I quit chidori, or the backup is canceled
    Then nothing waits for the end of that check
    And the earlier backups are unchanged, and the next backup works

  @services @ui
  Scenario: I restore a backup of a damaged catalog
    Given the catalog is damaged
    Then I am told so once, with the time when chidori made the newest backup
    And Back Up Now isn't offered, because it would fail
    And that stays so until the catalog passes its check
    When I choose Show Backups in Finder
    Then Finder shows the newest one, in the backup folder or in iCloud Drive
    When I choose How to Restore
    Then I see the steps in the browser

  @services @persistence @ui
  Scenario Outline: A change finds the catalog damaged
    Given a part of the catalog is damaged since the last check
    When I <change>
    Then nothing has changed, and I read that the catalog is damaged, not that I should try again
    And chidori says at once that I should restore the newest backup before I go on
    And it still says so after I open it again, and after a check that was already running
    But a fault that can pass, such as a locked file or a full disk, doesn't count as damage

    Examples:
      | change                                                   |
      | set the color label of photos, also of some out of view  |
      | rate photos                                              |
      | add or remove keywords                                   |
      | add or remove a keyword with its box in the Keyword List |
      | rename, move or delete a keyword                         |
      | undo or redo such a change                               |
      | set the color label of a folder                          |

  @ui
  Scenario: A damaged catalog is urgent
    Given messages about other things
    When chidori finds that the catalog is damaged
    Then the message about it comes first, with the symbol of danger
    And I can't dismiss it while the catalog is damaged
    And the Settings window shows it in the same way, with the same buttons

  @ui
  Scenario: VoiceOver says that the catalog is damaged
    When chidori finds that the catalog is damaged, together with other news
    Then VoiceOver says that first, and that it is urgent
    When I choose Show Backups in Finder and that doesn't work
    Then VoiceOver says only why
    When I choose it again and it works
    Then VoiceOver doesn't read the message again

  @services @persistence @ui
  Scenario Outline: I open chidori again after the last check found damage
    Given the last check found the catalog damaged
    And I <do this> before I open chidori again
    Then my library opens, and I can go on using it
    And chidori <says> that the catalog is damaged as soon as the library is there
    And it checks the catalog in the background, and then goes by what that finds

    Examples:
      | do this                                      | says         |
      | do nothing about it                          | says         |
      | restore a backup in the place of the catalog | doesn't say  |

  @services @persistence @ui
  Scenario: The catalog was damaged since the last check
    When I open chidori
    Then it checks the catalog in the background right away, without making a backup
    And browsing and labeling don't wait for that
    And if the catalog is damaged, I am told within seconds, also if the library can't be read
    And VoiceOver says so once, also if only the Settings window is open

  @services @persistence
  Scenario Outline: The catalog can't be read when a backup is due
    When SQLite can't read the root folder because <reason>
    Then no backup is made
    And chidori says that <news>

    Examples:
      | reason                                    | news                            |
      | that part of the catalog is damaged       | the catalog is damaged          |
      | of something else, such as a locked file  | the catalog couldn't be copied  |

  @services @ui
  Scenario: I switch a place while the catalog can't be read
    Given both places are on, and the catalog can't be read or copied
    Then chidori says so once, not for each place
    When I switch one of them off, or on again
    Then chidori still says so once, without waiting for the next backup
    And it stops saying so once the catalog can be read and copied again

  @ui
  Scenario Outline: The catalog is too damaged to be opened
    Given the catalog is so damaged that chidori can't open it
    And <backups>
    When I launch chidori
    Then the window says so with the words and the symbol for a damaged catalog
    And it offers <buttons>, and so does the Settings window
    And VoiceOver says that it is urgent
    And the files of the catalog are as they were

    Examples:
      | backups                                          | buttons                                    |
      | I chose a backup folder, or copies to iCloud     | Show Backups in Finder and How to Restore  |
      | chidori doesn't know where backups are           | How to Restore                             |

  @ui
  Scenario Outline: The catalog can't be used, and chidori can't tell that it is damaged
    When I launch chidori and <problem>
    Then the window says what to check first
    And it <offers> the buttons for restoring a backup, and so does the Settings window

    Examples:
      | problem                                     | offers        |
      | the catalog can't be opened                 | offers        |
      | the library can't be read from the catalog  | offers        |
      | a newer version has changed the catalog     | doesn't offer |

  @persistence @ui
  Scenario Outline: The catalog is gone when I launch chidori
    Given I had a library, and <the file>
    When I launch chidori
    Then the window says so, with the time when chidori made the newest backup, if it knows one
    And it offers the buttons for restoring a backup, and one to start with an empty catalog
    And nothing is created, changed or removed

    Examples:
      | the file                                                     |
      | the file of the catalog is missing                           |
      | the whole folder of the catalog is missing                   |
      | only the changes that SQLite kept next to the file are left  |
      | the file of the catalog is empty                             |
      | the file of the catalog has no catalog in it                 |

  @services @ui
  Scenario Outline: chidori knows that there was a catalog
    Given the file of the catalog is missing
    And <what chidori remembers>
    And the NAS isn't connected
    When I launch chidori
    Then the window says at once that the catalog is missing, without looking for the NAS

    Examples:
      | what chidori remembers                    |
      | I had a library, but never a backup       |
      | I chose a backup folder                   |
      | I chose one and switched it off           |
      | chidori made a backup                     |
      | copies to iCloud Drive are on             |
      | chidori once made a copy there            |

  @ui
  Scenario: I launch chidori for the first time
    Given chidori has never had a catalog on this Mac
    When I launch it
    Then it asks for my photo library and says nothing about backups

  @persistence @ui
  Scenario: The first launch was interrupted
    Given chidori quit before it had written anything to its new catalog
    And it remembers no catalog on this Mac
    When I launch it again
    Then the window says that the file is empty, but not that labels or keywords are gone
    And it offers a button to start with an empty catalog, and one with the steps for restoring a backup

  @persistence @ui
  Scenario: The file of the catalog can't be looked at
    Given the file of the catalog is there, but chidori can't read it, for example because it may not
    When I launch chidori
    Then the window says that the catalog can't be read
    And nothing is created, changed or removed

  @persistence @ui
  Scenario: I start with an empty catalog
    Given the window says that the catalog is missing or empty
    When I choose Start with an Empty Catalog
    Then chidori asks for my photo library, also after I open it again
    And an empty file and what was next to it are in a folder beside the new catalog, unchanged

  @persistence @ui
  Scenario: I restored a backup before I chose to start with an empty catalog
    Given the window says that the catalog is missing
    And I have put a backup in its place meanwhile
    When I choose Start with an Empty Catalog
    Then the restored catalog opens
    But if that one is damaged, the window says so and leaves it as it is

  @services @ui
  Scenario Outline: The backups of a damaged catalog can't be reached
    Given the catalog is damaged and <problem>
    When I choose Show Backups in Finder
    Then I am told why
    And if chidori finds a backup in the other place, Finder shows that one

    Examples:
      | problem                                      |
      | the volume with the backups isn't mounted    |
      | the volume with the backups doesn't answer   |
      | the backup folder was renamed or moved       |
      | iCloud Drive can't be read                   |
      | there is no backup                           |

  @filesystem
  Scenario: The volume's folder exists on the Mac without the NAS behind it
    When a backup is due
    Then nothing is written into that folder

  @domain @services
  Scenario: I keep files of my own next to the backups
    Given files and folders in the backup folder that chidori didn't make
    When old backups are removed
    Then my files and folders are still there

  @domain @services
  Scenario: The Mac's clock was wrong
    Given backups with a time in the future
    When chidori makes a new backup
    Then the new backup is kept
    And those with a time in the future are the first to be removed, except the one with the most labels, ratings, keywords and smart collections

  @ui
  Scenario: I see the last backup and make one myself
    When I open the Settings window
    Then I see when the last backup was made
    When I choose Back Up Now
    Then a backup is made and its time is shown

  @ui
  Scenario Outline: The Settings window says at a glance whether the catalog is backed up
    Given <moment>
    When I open the Settings window
    Then its part about backups begins with <status>, and VoiceOver reads that first

    Examples:
      | moment                                                      | status                                                          |
      | every place that is on has a backup                         | when the catalog was last backed up in all of them              |
      | a place has none yet, and nothing went wrong                | that there is none in that place yet, and that chidori makes it |
      | no copy in iCloud Drive is uploaded yet                     | that macOS uploads it by itself, but not that it is backed up   |
      | an older copy in iCloud Drive is uploaded, the newest isn't | when the older one was made                                     |
      | I haven't chosen a backup folder, and iCloud Drive is off   | that problem                                                    |
      | both places are switched off                                | that problem                                                    |
      | the volume with the backup folder isn't mounted             | that, with the symbol for a volume that is away                 |
      | a backup failed in one place, or in both                    | the problem of each, with the symbol of a problem               |
      | there has been no backup for days                           | how old the last one is                                         |
      | the catalog is damaged                                      | that danger                                                     |
      | the catalog can't be opened, or this is a development build | that the catalog isn't backed up                                |

  @ui
  Scenario Outline: The Settings window says when a backup was made as I would
    Given the last backup was made <when>
    When I open the Settings window
    Then it says <words>
    And the tooltip has the full date
    And at midnight the words change, also while the window is open

    Examples:
      | when                      | words                   |
      | today                     | today, and the time     |
      | yesterday                 | yesterday, and the time |
      | two to six days ago       | how many days ago       |
      | earlier, or in the future | the full date           |

  @ui
  Scenario: One place is done while the Settings window is open
    Given the backup folder and iCloud Drive are on, and the Settings window is open
    When a backup is made on the NAS, and the copy to iCloud Drive isn't there yet
    Then the Settings window already shows the new backup on the NAS
    And it shows the copy in iCloud Drive as soon as that is there

  @ui
  Scenario Outline: Something goes wrong in one place while the other isn't done yet
    Given the backup folder and iCloud Drive are on, and the Settings window is open
    When I choose Back Up Now, and <problem>
    Then the Settings window says so at once
    But VoiceOver says it once, when the whole backup has ended

    Examples:
      | problem                              |
      | the backup on the NAS fails          |
      | the copy to iCloud Drive fails       |
      | chidori finds the catalog damaged    |

  @ui
  Scenario: macOS uploads the copy while the Settings window is open
    Given the newest copy in iCloud Drive isn't uploaded yet
    And the Settings window is open
    When macOS has uploaded it
    Then the Settings window says so within seconds, without being closed and opened again
    And chidori looks for that only while the window is open and a copy isn't uploaded yet

  @domain @services @ui
  Scenario: I see how far a backup is
    Given the backup folder and iCloud Drive are on, and the Settings window is open
    When a backup is made, by me or by itself
    Then the Settings window has a bar for all of it, and below the bar what chidori does now:
      | preparing the backup, which is copying the catalog on the Mac and checking the copy |
      | sending it to the NAS                                                               |
      | checking the backup, which is reading it back from the NAS                          |
      | copying it to iCloud Drive                                                          |
    And the bar never goes back, and is never full while the backup is still being made
    And while nobody can say how far it is, as before chidori has reached the NAS, the bar moves without a number
    And the bar is there from the beginning of the backup to its end, so nothing jumps in between
    And Back Up Now is off meanwhile and never has a spinner
    And nothing elsewhere in chidori shows how far it is

  @domain @services @ui
  Scenario: The bar is as fast in each step
    Given a backup was made in this folder before, also before I opened chidori again
    When the next one is made
    Then sending and checking have the parts of the bar that they needed of the time then
    But for the first backup in a folder, they have equal parts
    And the rest always counts for the same few seconds

  @domain
  Scenario Outline: I see about how long a backup still takes
    Given a backup is sent to the NAS
    When <moment>
    Then the Settings window says <time>

    Examples:
      | moment                                                      | time                                                      |
      | it has just begun, or its speed isn't steady yet            | nothing about the time                                    |
      | its speed is steady                                         | about how long the whole backup still takes, rounded      |
      | the NAS gets faster or slower, and stays so                 | what fits the new speed, within a minute                  |
      | its speed goes up and down all the time                     | a time that gets shorter, and doesn't jump back and forth |
      | the NAS doesn't answer for a while                          | nothing about the time, instead of more and more          |
      | the NAS answers again                                       | a time again once the speed is steady                     |
      | the Mac slept meanwhile                                     | the same as if it hadn't                                  |
      | less than a minute is left                                  | that, and never how many seconds                          |

  @services @ui
  Scenario Outline: The number and the time end at once
    Given a backup is sent to the NAS, and the Settings window is open
    When <moment>
    Then the number and the time are gone at once, also if chidori still has something to finish or to clean up
    And the bar moves without a number until that is done
    But if iCloud Drive is on, its copy is made as always, and then the bar is there for that

    Examples:
      | moment                                                 |
      | the NAS is gone, and chidori notices, within a minute  |
      | the NAS is full                                        |
      | I switch off the backup folder                         |
      | I choose another backup folder                         |

  @services @ui
  Scenario: Nobody knows how long the upload to iCloud takes
    When the copy is in iCloud Drive, and macOS still uploads it
    Then the Settings window has no bar and no time for that, because macOS doesn't tell
    And it says that the copy isn't uploaded yet, as always

  @ui
  Scenario: I open the Settings window during a backup
    Given a backup is made while the Settings window is closed
    Then nothing asks how far it is
    When I open the Settings window
    Then it shows at once how far the backup is
    And it looks a few times per second at most, until the backup ends or I close the window

  @ui
  Scenario: VoiceOver tells how far a backup is
    Given a backup is made, and the Settings window is open
    When I go to the bar with VoiceOver
    Then it says what chidori does, how many percent are done, and about how long it still takes
    But VoiceOver never says that by itself, however often it changes

  @ui
  Scenario: I look at my backups while the catalog is fine
    When I open the Settings window
    Then it offers Show Backups in Finder and How to Restore
    When I choose Show Backups in Finder without a backup, or while the volume isn't mounted
    Then the Settings window says so
    And it stops saying so once there is a new backup

  @ui
  Scenario: I make a backup without opening the Settings window
    When I choose Back Up Now in the Library menu
    Then a backup is made
    And VoiceOver says once that it was made, or why not
    But if it is only in iCloud Drive, VoiceOver says that macOS still uploads it

  @ui
  Scenario Outline: Back Up Now is in the menu whenever it is in the settings
    Given <moment>
    Then Back Up Now in the Library menu is <state>, as in the Settings window

    Examples:
      | moment                                                         | state     |
      | I chose a backup folder, and chidori has just started          | available |
      | only copies to iCloud Drive are on                             | available |
      | there is no backup folder, and iCloud Drive is off             | gray      |
      | the backup folder and iCloud Drive are both switched off       | gray      |
      | a backup is being made                                         | gray      |
      | there is no library yet                                        | gray      |
      | the catalog is damaged                                         | gray      |
      | this is a development build                                    | gray      |

  @ui
  Scenario: I open the Settings window before the catalog is open
    When I open the Settings window while chidori is still starting
    Then it says that the catalog isn't open yet
    And it shows the backup folder once the catalog is open
    But if the catalog can't be opened, it says that it isn't backed up

  @ui
  Scenario: A backup failed
    When a backup fails
    Then I am told what happened and what to do
    But a NAS that is only away for a while isn't reported there

  @domain @ui
  Scenario: There has been no backup for days
    Given the last backup is older than three days, or there is none a day after I chose the folder
    Then the details say so
    And I can go on using chidori

  @services @filesystem @ui
  Scenario: I turn on copies in iCloud Drive
    Given there was never a copy in iCloud Drive
    When I turn on copies to iCloud Drive in the Settings window
    Then a copy is made there at once, in the folder "Chidori Backups"
    And there is a new one for each day, and the same ones are kept as on the NAS
    And the Settings window shows the last one and whether it is uploaded, in one line

  @ui
  Scenario Outline: VoiceOver says why the first copy in iCloud Drive wasn't made
    Given <moment>
    When I turn on copies to iCloud Drive in the Settings window
    Then VoiceOver says once <what>

    Examples:
      | moment                                            | what                                               |
      | the catalog is damaged, and chidori finds it then | that the catalog is damaged, and that it is urgent |
      | I know already that the catalog is damaged        | that the catalog is damaged, and that it is urgent |
      | iCloud Drive is off                               | that this is the problem                           |

  @services
  Scenario: The NAS is away, but iCloud Drive isn't
    Given copies to iCloud Drive are on
    And the NAS isn't connected
    When a backup is due
    Then the copy in iCloud Drive is made
    And the backup on the NAS is made within minutes after the NAS is back

  @services @filesystem @ui
  Scenario: iCloud Drive can't be used
    Given copies to iCloud Drive are on
    When iCloud Drive is off, can't be written to, or my iCloud storage is full
    Then I am told so
    But the backup on the NAS is made as always, and never waits for iCloud

  @domain @services @ui
  Scenario: Copies stay on the Mac without being uploaded
    Given copies to iCloud Drive are on
    When a copy has waited for its upload for three days, or for one day if none was uploaded since I turned them on
    Then the details say so
    And the last copy that is really in iCloud stays, however many newer ones there are

  @services @ui
  Scenario: I turn off copies in iCloud Drive
    When I turn off copies to iCloud Drive
    Then no more are made
    And those that are there stay, which the Settings window says before, and VoiceOver afterwards

  @filesystem @services
  Scenario: I keep files of my own next to the copies in iCloud Drive
    When old copies are removed
    Then my files and folders are still there

  @services @ui
  Scenario Outline: I choose where the catalog is backed up
    Given the backup folder is switched <folder> and iCloud Drive is switched <iCloud>
    And both have a backup from four days ago
    Then the Settings window says <status>
    And what counts as overdue is <overdue>
    When a backup is due, or I choose Back Up Now
    Then <new backups> new

    Examples:
      | folder | iCloud | status                                | overdue           | new backups               |
      | on     | on     | how old the last one in each is       | each of them      | one in each is            |
      | on     | off    | how old the last one in the folder is | only the folder   | only one in the folder is |
      | off    | on     | how old the last one in iCloud is     | only iCloud Drive | only one in iCloud is     |
      | off    | off    | that the catalog isn't backed up      | nothing           | none is                   |

  @services @ui
  Scenario: Both backups are off
    When I switch off the backup folder and iCloud Drive
    Then the Settings window and the details say that my keywords, color labels and everything else in the catalog aren't backed up, because both are off
    And the details have a button that opens the Settings window
    And I can go on using chidori

  @services @ui
  Scenario: I switch a place off and on again
    Given a place has a backup
    When I switch it off
    Then the Settings window still shows the folder, when its last backup was made and how long that took
    And no backup there is removed
    When I switch it on again
    Then the next backup is due once the last one is a day old, or after I have changed a lot
    And chidori doesn't call it overdue because of the days while it was off

  @domain @services
  Scenario Outline: I switch a place on again while backups are missing
    Given <before> when I switched the place off
    When I switch it on again, after a moment or after months, and no backup can be made
    Then <what happens>

    Examples:
      | before                                    | what happens                  |
      | its last backup was overdue               | I am still told so            |
      | half a day was left until I would be told | I am told so after half a day |

  @domain @services
  Scenario: I turn on iCloud Drive again and the new copy isn't uploaded
    Given the last copy that was uploaded is from months ago
    When I turn on copies to iCloud Drive, and the new copy has waited for a day
    Then I am told so

  @services @ui
  Scenario: I switch the folder on without having chosen one
    When I switch on the backup to a folder
    Then I am asked for the folder, and a backup is made there
    But if I cancel, the switch stays off

  @services
  Scenario: I choose a folder while it is switched off
    When I choose a folder in the Settings window
    Then its switch is on

  @services
  Scenario Outline: I switch a place off while a backup is made
    Given a backup to the folder is running
    When I switch off <place>
    Then <what happens>
    And nothing unfinished is left
    And I am not told that the catalog is backed up

    Examples:
      | place        | what happens                                          |
      | the folder   | that backup ends, and I am told of no problem with it |
      | iCloud Drive | no copy is made there                                 |

  @services @ui
  Scenario: A place that is off says nothing
    Given one place is switched off
    When its volume or iCloud Drive can't be reached
    Then I am told nothing about it
    But I am still told what is wrong with the other one, also that the catalog can't be read

  @services
  Scenario: I look for a backup in a place that is off
    Given both places have backups, and both are switched off
    When I choose Show Backups in Finder
    Then Finder shows the newest one of both

  @services @ui
  Scenario: I compare how long the backups take
    When a backup is made in the folder and in iCloud Drive
    Then the Settings window shows for each how long it took, also after I open chidori again
    And for iCloud Drive it says that this is without the upload, which macOS makes afterwards
    And it is the same if the Mac slept or its clock was set meanwhile
    But for a backup from before chidori measured this, it shows nothing

  @ui
  Scenario Outline: The settings of the switches fit other versions of chidori
    When I <change> chidori
    Then <result>

    Examples:
      | change                                    | result                                                   |
      | update, with a backup folder              | its switch is on, and its last backup is still known     |
      | go back to a version without the switches | it still finds the folder, also if I had switched it off |

  @ui
  Scenario: A development build never writes to the NAS
    When I use a development build
    Then it makes no backups
    And the Settings window says so
