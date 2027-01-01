Feature: Labels and keywords follow photos that I move soon
  A label or keyword follows a moved photo only if chidori has its fingerprint. So chidori
  reads it in the background right after I label the photo, and daily checks
  read photos with a label or keywords before all others.

  @services
  Scenario Outline: A label follows a photo that I move right after labeling it
    Given an indexed photo that no check has read yet
    When I give it a color label
    And I move it to another folder before any check runs
    And <discovery>
    And a scheduled rescan runs
    Then the photo has its label in the new folder

    Examples:
      | discovery                                                |
      | nothing else happens                                     |
      | I open the new folder first                              |
      | I open the old folder first                              |
      | chidori only reads the fingerprints that are left        |
      | a check reaches its hashing limit after the new folder   |

  @services
  Scenario: A keyword follows a photo that I move right after adding it
    Given an indexed photo that no check has read yet
    When I give it a keyword, and it was read in the background
    And I move it to another folder
    And chidori only reads the fingerprints that are left
    Then the photo has its keyword in the new folder after the next scheduled rescan

  @services
  Scenario Outline: Whatever gives a photo a label or keyword has it read
    Given a photo that no check has read yet
    When <change>
    Then chidori reads it in the background

    Examples:
      | change                                |
      | I give it a color label               |
      | I add a keyword to it                 |
      | I undo the removal of its label       |
      | I undo deleting its only keyword      |
      | I redo giving it a label              |

  @services
  Scenario: A change that gives a photo nothing has nothing read
    When I remove a label or a keyword, or rename a keyword
    Or a change is refused, or gives a photo only what it has already
    Then no photo is read because of that

  @services
  Scenario: Photos with keywords are read first
    Given more photos without fingerprints than one check may hash
    And I gave a keyword to the last of them
    When chidori reads the fingerprints that are left
    Then that photo has a fingerprint

  @services
  Scenario: A copy of a labeled photo stays without the label
    Given a photo that I just labeled
    When I copy it to another folder
    And a scheduled rescan runs
    Then the photo keeps its label in its place
    And the copy has none

  @services
  Scenario Outline: A copy never takes the label of a photo that is still in its place
    Given a labeled photo, and a check that found <what> missing
    When it is back in its old place, and nothing has looked there since
    And a copy of the photo appears in another folder
    And <discovery>
    Then the photo has its label in its old place and isn't missing anymore
    And the copy has none

    Examples:
      | what              | discovery                                     |
      | the photo         | I open the folder of the copy                 |
      | its folder        | I open the folder of the copy                 |
      | a folder above it | I open the folder of the copy                 |
      | its folder        | I open it, and the daily check starts         |
      | its folder        | only that folder is checked                   |
      | its folder        | the folder of the copy is indexed             |

  @services @filesystem
  Scenario Outline: The Mac still says that the photo is gone
    Given a labeled photo, and <what> was away for a while
    And it is back in its old place, but the Mac still says that nothing is there
    When a copy of the photo appears in another folder, however chidori finds it
    Then the photo keeps its label in its old place
    And the copy has none, also after the next check

    Examples:
      | what              |
      | the photo         |
      | its folder        |
      | a folder above it |

  @services
  Scenario Outline: The Mac still says the size of another photo
    Given a labeled photo that is missing, and another photo in <place> for a moment
    And the labeled photo is in <place> now, but the Mac still says the size of the other photo
    When a copy of the photo appears in another folder, however chidori finds it
    Then the copy doesn't get the label

    Examples:
      | place                 |
      | its old place         |
      | the place of its twin |

  @services
  Scenario: The photo is back but can't be opened, and the Mac still says the size of another photo
    Given a labeled photo that is missing, and another photo in its old place for a moment
    And the labeled photo is back, but another program has locked it
    When a copy of the photo appears in another folder, however chidori finds it
    Then no photo gets the label
    When the photo can be opened again, and the next check runs
    Then it has its label in its old place, and the copy has none

  @services
  Scenario Outline: What can't be opened in the old place holds up the label only once
    Given a labeled photo that I moved to another folder
    And <something> in its old place that can't be opened, such as without permission
    When chidori finds the photo in the new folder
    Then it has no label there yet, because the Mac could say what was in the old place before
    When chidori looks again at least 45 seconds later, mostly in the next check
    Then <result>

    Examples:
      | something                | result                                                                    |
      | a photo of another size  | the photo has its label in the new folder                                 |
      | a folder                 | the photo has its label in the new folder                                 |
      | a photo of the same size | the label stays with the missing photo, because that one can be the photo |

  @services
  Scenario Outline: The label stays where it is until chidori knows whether the photo is back
    Given a labeled photo that is missing, and a new photo with the same content in another folder
    When chidori looks for the missing photo in its old place, and <problem>
    Then no photo gets the label, and nothing changes for either of them
    And the next check looks there again

    Examples:
      | problem                              |
      | the NAS doesn't say what is there    |
      | the file there can't be read         |
      | the NAS disconnects                  |
      | I open a folder or stop the check    |

  @services
  Scenario: A folder can be read again that couldn't be read before
    Given a folder that couldn't be read in the last check
    And a labeled photo that I moved there, and a copy of it in another folder
    When a check of all folders runs, and it can read the folder again
    Then the label goes to neither of the two, because nobody can tell which one was moved

  @services
  Scenario Outline: The photo may be in a folder that couldn't be read
    Given a folder that couldn't be read in the last check
    And a labeled photo that I moved there, and a copy of it in another folder
    When <what finds the copy>, before a check of all folders has tried the first one again
    Then the copy doesn't get the label, because nobody knows what is in that folder
    When the next check of all folders <result>
    Then the label <place>

    Examples:
      | what finds the copy                  | result               | place                      |
      | I open the other folder              | can read the folder  | goes to neither of the two |
      | I check the other folder for changes | can read the folder  | goes to neither of the two |
      | chidori indexes the other folder     | can read the folder  | goes to neither of the two |
      | I open the other folder              | can't read it either | goes to the copy           |

  @services
  Scenario Outline: However much chidori checks before that, the label waits
    Given a labeled photo waits for its label because a folder couldn't be read, and a copy of it is in another folder
    When I check other folders for changes and open some, again and again
    Then the copy still doesn't get the label
    When <what happens to the folder>
    Then the label <place>

    Examples:
      | what happens to the folder                          | place                                |
      | the next check of all folders finds the photo in it | goes to neither of the two           |
      | the next check of all folders can't read it either  | goes to the copy                     |
      | I open it, and the photo isn't there                | goes to the copy within minutes      |
      | it is gone, and chidori notices                     | goes to the copy with the next check |

  @services
  Scenario Outline: The label still waits after I stop a check or quit
    Given a labeled photo waits for its label because a folder couldn't be read
    When <what happens>
    And I check another folder for changes
    Then the label still waits, until a check of all folders has tried that folder

    Examples:
      | what happens                                                  |
      | I stop a check of all folders before it has tried that folder |
      | I quit chidori and open it again                              |

  @services
  Scenario: A folder that can never be read doesn't hold up labels again and again
    Given a label waits because a folder couldn't be read
    When I move another labeled photo, and open its new folder
    Then its label waits for the same check of all folders
    But once that check couldn't read the folder either, the labels of photos that I move later don't wait for it
    And if the folder could be read in between and fails again, the next label waits once more

  @services
  Scenario: I solve the problem of a folder that couldn't be read
    Given a labeled photo that I moved, and its label waits because a folder couldn't be read
    When the folder can be read again, and I open it or check it for changes
    Then the photo has its label in its new place within minutes

  @services
  Scenario: Another photo in the old place doesn't keep the label from following
    Given a labeled photo that I moved to another folder
    And another photo in its old place, also one with the same size and time
    When I open the new folder
    Then the photo has its label there soon

  @services
  Scenario: Labels follow a folder with many photos into another one without looking for each of them
    Given a folder with many photos that I moved into another folder
    When chidori recognizes them
    Then it looks for the old folder only a few times, and never for its photos

  @services
  Scenario Outline: Labels stay when I rename or move a folder above others
    Given labeled photos in a folder two levels below another one
    When I <change> the upper one on the NAS
    And chidori has indexed and checked it in its new place
    Then each photo has its label there, and none is missing

    Examples:
      | change                   |
      | rename                   |
      | move into another folder |

  @services
  Scenario: Twins change places while their folder is away
    Given a labeled photo and a twin of it in a folder that is missing
    When the folder is back, and the two have changed places
    And a scheduled rescan runs
    Then the photo has its label in its new place

  @services
  Scenario: Twins change places while their folder is away, and a copy appears elsewhere
    Given a labeled photo and a twin of it in a folder that is missing
    When the folder is back, and the two have changed places
    And a copy of the labeled photo appears in another folder, however chidori finds it
    Then neither the copy nor the twin gets the label
    And the label stays with the missing photo

  @services
  Scenario Outline: A large move is recognized although I keep opening folders
    Given many labeled photos that I moved to another folder
    And copies of other labeled photos in that folder, whose originals are still in their places
    And <what chidori knows>
    When I open a folder again and again, or quit, while chidori recognizes them
    Then some more of them have their labels in the new place, or are known to be gone, each time
    And in the end all of them have their labels, and no copy has one

    Examples:
      | what chidori knows                                        |
      | chidori has found out that they are gone from the old one |
      | nothing has looked at the old folder since                |

  @services
  Scenario Outline: A copy gets no label if its photo is in the place of another one
    Given a labeled photo that I moved to the place of another photo, which I moved too
    And a new copy of the labeled one, and many other new copies
    When chidori recognizes them, <how>
    Then no photo gets the label, whichever of the two photos is larger
    And the label stays with the missing photo

    Examples:
      | how                                   |
      | without an interruption               |
      | while I open a folder again and again |

  @services
  Scenario: A large move of photos that I have twice
    Given many labeled photos that I moved, and an old copy of each in another folder
    When I open a folder again and again while chidori recognizes them
    Then all of them have their labels in the new place, and no old copy has one

  @services
  Scenario Outline: A photo moves on while chidori is interrupted
    Given a new copy of a labeled photo that isn't in its old place
    And chidori has looked at some places before I opened a folder
    When the labeled photo gets to one of these places, <from where>
    And chidori goes on
    Then the copy gets no label, and the label stays with the missing photo

    Examples:
      | from where                                              |
      | from a place where chidori hasn't looked yet            |
      | from a folder that I open, expand or remove after that  |
      | from outside the library, at the same time as the copy  |

  @services
  Scenario Outline: A photo comes from outside the library while chidori is interrupted
    Given a labeled photo that I moved out of the library, and a new copy of it
    And chidori has looked at some places before I opened a folder
    When the labeled photo replaces another one in one of these places
    And <what happens next>
    Then <result>

    Examples:
      | what happens next                                      | result                                 |
      | the same check goes on                                 | the copy can get the label             |
      | a new check of all folders begins                      | the label stays with the missing photo |
      | the NAS goes away and is back before the check goes on | the label stays with the missing photo |

  @services
  Scenario Outline: Photos that take long to recognize don't keep the others from their labels
    Given <a slow photo>, and other labeled photos that I moved
    When I open a folder again and again, always before chidori can be done with that one at once
    Then the others have their labels in the new place after a while

    Examples:
      | a slow photo                                  |
      | a new copy of a photo that I have very often  |
      | a labeled photo that I moved, with many twins |

  @services
  Scenario: Many twins of one photo take nothing from the others
    Given a missing labeled photo with more twins than chidori reads for one photo
    And another one that is in the place of its twin, with a new copy in another folder
    When chidori recognizes the first one
    Then the copy of the other one gets no label

  @services
  Scenario Outline: A twin that can't be read holds up only its photo, and only once
    Given a labeled photo that is missing, a twin of it, and a new photo with the same content
    When the twin can't be read while a check compares them
    Then the new photo gets no label in this check, and other photos get theirs
    When <what happens> in the next check
    Then <result>

    Examples:
      | what happens                              | result                               |
      | the missing photo is in the twin's place  | the label stays with the missing one |
      | the twin still can't be read              | the new photo gets the label         |

  @services
  Scenario: The NAS goes away while a twin that can't be read holds up its photo
    Given a labeled photo that is missing, a twin of it that can't be read, and a new photo with the same content
    When the NAS goes away during the check, and that goes on afterwards
    Then the new photo gets no label in this check
    But it gets the label in the next one, if the twin still can't be read

  @services
  Scenario: Photos without a label, rating or keywords are recognized without looking for them
    Given moved photos of which only some have a label
    When chidori recognizes them
    Then it looks only for the labeled ones in their old place

  @services
  Scenario: I label a photo right before chidori takes a copy for it
    Given a photo without a label that was missing and is back in its place
    And a copy of it in another folder
    When I give one of the two a label right before chidori matches them
    Then the label stays where I gave it
    And the next check finds the original in its place

  @services
  Scenario: Labeling a moved photo before it was recognized
    Given a photo that I moved to another folder, which no check has compared yet
    When I label it there
    And a scheduled rescan runs
    Then it is the same item as before the move, with the label

  @services
  Scenario: A labeled photo takes the place of another moved photo
    Given a photo without a label and a labeled one in another folder, both with fingerprints
    When I move the first one to a new folder, and the labeled one to its old place
    And chidori only reads the fingerprints that are left
    Then the labeled photo has its label in its new place
    And the other photo has none

  @services
  Scenario Outline: Labeled photos change places
    Given labeled photos with fingerprints in several folders
    When <change>
    And any one of the folders is checked first
    And a scheduled rescan runs
    Then each photo has its own label in its new place

    Examples:
      | change                                                             |
      | two of them swap their places                                      |
      | three of them take the place of the next one in a circle           |
      | one moves to an empty folder, and each other one to the place left |

  @services
  Scenario: Every photo of a folder takes the place of the one before it
    Given a folder of labeled photos with fingerprints
    When the first one moves to a new folder, and each other one takes the name of the one before it
    And chidori only reads the fingerprints that are left
    Then each photo has its own label in its new place

  @services
  Scenario: I open a folder while chidori follows photos that changed places
    Given labeled photos that took each other's places
    When I open a folder while a check looks for their old places
    Then no label is on another photo
    And after the next check each photo has its own label in its new place

  @services
  Scenario Outline: Labeled twins change places
    Given photos with fingerprints that have the same size and the same modification time
    And one or more of them have a label or keywords
    When <change>, in one folder or across folders
    And a scheduled rescan runs
    Then each label and keyword is on its photo in the new place
    And the other photos have none

    Examples:
      | change                                                             |
      | two of them swap their places                                      |
      | three of them take the place of the next one in a circle           |
      | one moves to an empty folder, and each other one to the place left |
      | one takes the place of another one that I deleted                  |

  @services
  Scenario: A twin is where a missing photo was
    Given a labeled photo that I deleted, and a check has seen that
    When a photo with the same size and modification time takes its place
    And the folder is checked in any way
    Then the label stays with the missing photo

  @services
  Scenario Outline: A check that is interrupted finds a twin where a missing photo was
    Given a labeled photo that is now in the place of a twin, in a folder that the check has looked at
    And I opened the folder where the labeled photo was
    When the check goes on, and ends early once more because <reason>
    And goes on again until it is finished
    Then the label is on the photo in its new place

    Examples:
      | reason              |
      | I open a folder     |
      | the NAS goes away   |

  @services
  Scenario Outline: Twins that can't be read
    Given a labeled photo that swapped its place with a twin
    When <problem> while a scheduled rescan reads it
    Then nothing changes
    And the label follows its photo in the next check

    Examples:
      | problem                 |
      | the photo is unreadable |
      | the photo changes       |
      | the NAS goes away       |

  @services
  Scenario: Only twins with a label or keywords are read again
    Given labeled photos without a twin, twins without a label, and copies of a labeled photo
    When scheduled rescans run
    Then none of them is read again

  @services
  Scenario: More labeled twins than one check may read
    Given more labeled twins than the hashing limit
    When checks run one after the other, also after quitting
    Then each check reads at most as many as the limit
    And all twins are read in turn, those in the folder checked longest ago first
    And those that a check left are read with the fingerprints that are left

  @services
  Scenario: Twins of a photo that is gone
    Given a labeled photo that is gone, and more twins of it than a check reads at once
    When a scheduled rescan notices that
    Then it reads some of the twins, and the next one reads the others
    And after that, they aren't read again because of this photo

  @services
  Scenario: Every read of a file counts towards the limit
    Given twins that changed places, some with a label
    When a scheduled rescan runs
    Then it counts each time that it read a file for its fingerprint

  @services
  Scenario Outline: Twins of a deleted photo are read by one check only
    Given a labeled photo with unlabeled twins
    When I delete it, and that is noticed <when>
    And scheduled rescans run
    Then only the first one that finishes reads the twins

    Examples:
      | when                    |
      | when I open its folder  |
      | by the scheduled rescan |

  @services
  Scenario: A photo that went missing before the update
    Given a catalog of an earlier release with missing photos that have a label
    When I update chidori
    Then all labels, keywords and photos are as before
    And the twins of those photos aren't read because of them

  @services
  Scenario: Another photo that chidori has never seen is in the old place
    Given a labeled photo that I moved to another folder
    When a photo with the same size and modification time takes its place
    And a scheduled rescan runs
    Then the photo has its label in the new folder
    And the one in the old place has none

  @services
  Scenario: A moved photo changes its place again before chidori recognized it
    Given a labeled photo that was found in a new folder, but not compared yet
    When it swaps that place with a twin
    And a scheduled rescan runs
    Then the label is on the photo in its last place, and never on the twin

  @services
  Scenario Outline: I label a photo whose twin is in its place unnoticed
    Given twins without a label or keywords that swapped their places
    When I give the photo in one of the places <something>
    And it is read right after that
    Then the photo that is really in that place has it, also after more checks
    And the other one has nothing

    Examples:
      | something |
      | a label   |
      | a keyword |

  @services
  Scenario: I give several labels and keywords quickly
    Given twins without a label or keywords that swapped their places
    When I give the photo in one of the places a label and a keyword before or while it is read
    Then the photo that is really in that place has both

  @services
  Scenario Outline: The first label can't be read in time
    Given twins without a label or keywords that swapped their places
    When I label the photo in one of the places, and <what happens>
    And a scheduled rescan runs
    Then the photo that was in that place before has the label

    Examples:
      | what happens                                         |
      | I quit chidori before it was read                    |
      | it can't be read until the next check                |
      | it is moved or deleted on the NAS before it was read |

  @services
  Scenario Outline: The catalog can't be changed right after the first label
    Given twins without a label or keywords that swapped their places
    When I label the photo in one of the places, and saving which photo is there fails <how often>
    And a scheduled rescan runs once saving works again
    Then <photo> has the label

    Examples:
      | how often  | photo                                   |
      | once       | the photo that is really in that place  |
      | every time | the photo that was in that place before |

  @services
  Scenario Outline: I label a missing photo, and its twin is in its place
    Given twins without a label that swapped their places before chidori had read both
    And the photo that chidori knows in one of the places is missing
    When I label it
    And its twin is found in that place by <discovery>
    Then the twin doesn't have the label, also after more checks
    And the label stays with the missing photo

    Examples:
      | discovery           |
      | an index job        |
      | opening the folder  |
      | a scheduled rescan  |

  @services
  Scenario: I label a photo that replaced another one while a check compared them
    Given two labeled photos with the same size and modification time that I moved to another folder
    When another file replaces one of them while a check reads it once more, and can't be read yet
    And I label the photo that I see there
    And two more scheduled rescans run
    Then that photo has the label
    And the label of the replaced one stays with the missing photo

  @services
  Scenario: I give a photo a keyword while its folder is indexed again
    Given a labeled photo that took the place of a twin without a label, unnoticed
    When I give the photo in that place a keyword while an index job reads the folder
    And a scheduled rescan runs
    Then the photo has its label and the keyword there
    And no photo is missing

  @services
  Scenario: I give more to a labeled photo whose twin is in its place unnoticed
    Given a photo with a label that swapped its place with a twin
    When I give another label or keyword to the photo that I see in its old place
    And a scheduled rescan runs
    Then the first photo has all of it, in its new place

  @services
  Scenario Outline: I label a photo with a twin, and it changes before it was read
    Given twins that didn't change places
    When I label one of them and <what happens> before it was read
    And a scheduled rescan runs
    Then it has its label

    Examples:
      | what happens                     |
      | it is moved                      |
      | only its date on the NAS changes |

  @services
  Scenario: Undo gives a label back to a photo and not to a place
    Given a photo whose label I removed, and that swapped its place with a twin since
    When I undo that and a scheduled rescan runs
    Then the photo has its label in its new place

  @services
  Scenario: I add a keyword that a photo already had from before
    Given a photo with an older keyword that got its first new label and wasn't read since
    When I add the same keyword to it again
    And another photo with the same size and time is in its place
    Then the keyword and the label stay with the first photo

  @services
  Scenario: Only photos with twins are read once more
    Given photos with fingerprints
    When I give them labels or keywords
    Then only those with a twin or a copy are read, once after the first label or keyword

  @services
  Scenario: I open a folder right after I labeled many photos
    Given a large library in which I have just labeled many photos
    When I open a folder while chidori looks for their twins
    Then the folder is checked without waiting for all of them

  @ui
  Scenario: The grid shows the twin that I labeled
    Given a photo whose thumbnail I have seen, and that swapped its place with a twin unnoticed
    When I label the photo in its old place
    Then its thumbnail shows the twin, which is really there
    And it stays selected

  @ui
  Scenario Outline: The window learns of the twin before my change is done
    Given a photo that swapped its place with a twin unnoticed
    When I give the photo in its old place <something>
    And the window shows the twin before it hears that this is saved
    Then it goes on showing the twin, with what I gave it
    And the thumbnails in both places show the photos that are really there

    Examples:
      | something |
      | a label   |
      | a rating  |
      | a keyword |

  @services @ui
  Scenario: Thumbnails of twins that changed places
    Given labeled twins whose thumbnails I have seen
    When they change places and a scheduled rescan runs
    Then the thumbnail in each place shows the photo that is there now, also in the open window

  @services
  Scenario Outline: A thumbnail is new although something goes wrong right after that
    Given a labeled photo, and another photo with the same size and time in its place
    When a check finds the other photo, and then <problem>
    Then the window doesn't keep the old thumbnail

    Examples:
      | problem                            |
      | the NAS disconnects                |
      | the catalog can't be written       |
      | that photo can't be read once more |

  @services
  Scenario Outline: A photo in a taken place never gets a label that may be of another one
    Given a photo that was moved away, and a labeled photo in another folder
    And <problem>
    When a photo with the same content as the labeled one is in the old place of the first
    And the folders are checked
    Then it has no label
    And the labels stay with the photos I gave them to

    Examples:
      | problem                                                                       |
      | the labeled photo was moved, and a missing photo with another label is a copy |
      | the labeled photo is still in its place                                       |
      | the old place of the labeled photo can't be looked up yet                     |

  @ui
  Scenario: Labeling never waits for the NAS
    Given a slow NAS
    When I label a photo, and then several selected ones
    Then all of them show their labels at once
    And each of them can be moved safely once it was read

  @ui
  Scenario: Removing a label reads nothing
    When I remove the label of a photo
    Then nothing is read from the photo

  @services
  Scenario Outline: Another photo takes the place of the one I labeled
    Given a photo that is read right after I labeled it
    When another photo takes its place <when>
    Then the label never follows the other photo

    Examples:
      | when                                          |
      | while it is read                              |
      | right after it was read, before that is saved |
      | while a scheduled rescan reads it             |

  @services
  Scenario: Labeling thousands of photos
    Given thousands of indexed photos that no check has read yet
    When I label all of them, and some of them again
    Then each of them is read once, one at a time
    And opening folders and indexing go on meanwhile

  @services
  Scenario: Pausing an index job doesn't stop this
    Given an index job runs while labeled photos are read
    When I pause the job
    Then the labeled photos are still read

  @services @ui
  Scenario Outline: The photos I labeled can't be read
    Given <problem>
    When I label several photos
    Then they have their labels, and I see no error
    And <result>
    And the next scheduled rescan reads those that are left

    Examples:
      | problem                              | result                                   |
      | one photo can't be read              | the others are still read                |
      | the NAS goes away or doesn't answer  | chidori doesn't try the others           |
      | many photos can't be read            | each is tried once, and the others are read |
      | the volume isn't mounted             | nothing is read                          |
      | some of them are missing             | the others are still read                |

  @services
  Scenario: The catalog refuses to save that one of the photos I labeled was read
    Given several labeled photos that chidori is reading
    When saving what was read of one of them fails
    Then it is read and saved once more, and not again if that fails too
    And the others are still read
    And the next scheduled rescan reads it if it is left

  @services
  Scenario: Labeled photos are read first
    Given more photos without fingerprints than one check may hash
    And I labeled the last of them
    When chidori reads the fingerprints that are left
    Then the labeled photo has a fingerprint
    # A check of all folders comes before that, and doesn't wait for these photos.

  @services
  Scenario: An interrupted check goes on with the other labeled photos
    Given a check that is reading labeled photos
    When I open a folder and the check goes on afterwards
    Then the labeled photos that were already read aren't read again
    And the hashing limit covers the whole check

  @services
  Scenario: A check tries a labeled photo that can't be read only once
    Given a labeled photo that can't be read
    When a scheduled rescan runs
    Then it is tried once, and all other photos are read
    When I open a folder during the check and it goes on afterwards
    Then the photo isn't tried again

  @ui
  Scenario: Labeled photos that can't be read don't hold up a check
    Given as many labeled photos that can't be read as one pass may hash
    When a check reaches its hashing limit and goes on a moment later
    Then it doesn't try them again, and reads the other photos
    But they are tried once more after the next check

  @services
  Scenario Outline: A photo that no check reads doesn't keep a label from coming back
    Given a labeled photo, and another photo of the same size that no check has read yet
    And <reason>
    When I move the labeled photo to another folder
    And the next check runs, or chidori only reads the fingerprints that are left
    Then the photo has its label in the new folder

    Examples:
      | reason                                                                        |
      | the other one was indexed by a job that I paused and abandoned                |
      | its folder can't be read since, and was never completely indexed              |

  @services
  Scenario: A label waits for a folder that was completely indexed and can't be listed since
    Given a labeled photo, and another photo of the same size in such a folder that no check has read yet
    When I move the labeled photo to another folder
    And chidori only reads the fingerprints that are left
    Then the label stays with the missing photo
    But after the next check of all folders, the photo has its label in the new folder

  @services
  Scenario Outline: A copy that no check has read yet still counts
    Given a labeled photo, and a copy of it that no check has read yet
    And <reason>
    When I move the labeled photo to another folder
    And checks run
    Then neither the copy nor the photo in the new folder has the label
    And the label stays with the missing photo

    Examples:
      | reason                                                                  |
      | the copy was indexed by a job that I paused and abandoned               |
      | its folder was completely indexed before, and can't be listed since     |
