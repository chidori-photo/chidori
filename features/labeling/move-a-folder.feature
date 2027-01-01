Feature: Moving or renaming a folder outside chidori
  Labels, ratings and keywords follow a photo that I move, but only if chidori can recognize it. The
  details of the toolbar button say whether that is so for all labeled photos of the open folder and
  its subfolders. "Labeled" are photos and videos with a color label, a rating or keywords.

  @services @ui
  Scenario Outline: A folder that is safe to move
    Given an open folder with labeled photos, also in its subfolders
    And all of them were read
    And its folders were read completely during the last day, and all other indexed ones during the last two
    # For the others it is enough that a check asked them and they hadn't changed (changed-folders.feature).
    When I open the details
    Then they say that the folder is safe to move or rename, and how many labeled photos it has
    When I <move> it in Finder, and chidori checks for changes
    Then every photo in it has its color label, rating and keywords

    Examples:
      | move                         |
      | rename                       |
      | move into another folder     |

  @services
  Scenario: The answer never promises too much
    Given a library in which photos were copied, moved, changed, deleted, labeled and read in any order
    And some of its files can't be read, and some of its folders were never indexed
    When the details say that a folder is safe to move
    And I move it to an indexed place, also while chidori checks for changes
    Then every photo in it has its color label, rating and keywords, once all files can be read

  # Not promised: that chidori knows what no check has seen, or what comes after the answer.
  @services
  Scenario Outline: What the answer can't know
    Given a folder that the details call safe to move
    And <what chidori doesn't know>
    When I move it
    Then the label, rating and keywords of that photo may stay with the missing photo, or go to a copy with the same content
    But they are never lost, and never go to a different photo
    And all other photos in the folder keep theirs

    Examples:
      | what chidori doesn't know                                                                    |
      | a photo in it, or a copy of one, was added, changed, moved or deleted since the last checks |
      | I label a photo only after the answer                                                        |

  @services
  Scenario Outline: The next check finds the copy that the last one couldn't see
    Given a folder that the details call safe to move
    And a copy of a labeled photo in it came to another folder <when>
    When the next check of all folders is over, and I move the folder
    Then the label follows its photo, and the copy has none

    Examples:
      | when                                                                            |
      | right after the last check                                                      |
      | right before the last check asked that folder, and the Mac gave its older time  |
      | right before the last check listed that folder, and the Mac gave its older list |

  @services
  Scenario: A move to a folder that isn't indexed
    Given a folder that is safe to move within the indexed folders
    When I move it into a folder that isn't indexed
    Then its photos are missing, and keep their labels, ratings and keywords
    When I move it back
    Then every photo in it is there again, with all of that

  @domain @ui
  Scenario Outline: Something isn't known yet
    Given an open folder with labeled photos
    And <what is missing>
    When I open the details
    Then they say not to move the folder yet, and why
    And a button does what is missing

    Examples:
      | what is missing                                                              |
      | some of them weren't read yet                                                |
      | I have just labeled one, and its file wasn't read since                      |
      | another photo of the library with the same size wasn't read yet              |
      | a copy of one is new in another folder, and wasn't compared yet              |
      | another folder of the library wasn't checked for two days, so a copy of one may be there, or a known one gone |
      | one of its subfolders wasn't read completely for a day, so photos may have changed |

  # A copy there would get the label as soon as chidori can look, or both would be new at once.
  @domain @services @ui
  Scenario Outline: chidori can't look somewhere else in the library now
    Given an open folder with labeled photos that were all read
    And <somewhere else>
    When I open the details
    Then they say not to move the folder yet, and why
    And there is no button, because a check changes nothing

    Examples:
      | somewhere else                                                                |
      | another folder that was indexed couldn't be read for two days                 |
      | another folder still has to be indexed                                        |
      | a photo with the same size as a labeled one can't be read                     |

  @domain @services
  Scenario: Another folder couldn't be read just once
    Given an open folder that is safe to move
    And another folder that was checked yesterday and can't be read today
    When I open the details
    Then they still say that the folder is safe to move
    When I move it, and a known copy of a labeled photo is in the other folder
    Then the label waits with the missing photo until the other folder can be read, and then follows

  @domain @ui
  Scenario Outline: Some photos can't be recognized after a move
    Given an open folder with a labeled photo that <problem>
    When I open the details
    Then they say not to move the folder, how many photos that is about, and why

    Examples:
      | problem                                          |
      | is in the folder a second time                   |
      | has a copy that went missing                     |
      | is an empty file                                 |

  @domain @services @ui
  Scenario: Photos that can't be read
    Given an open folder with labeled photos that chidori has no permission to read
    When I choose Read Them Now
    Then the details say how many couldn't be read, and why
    And I can try again

  @domain
  Scenario Outline: A folder inside it that chidori doesn't know completely
    Given an open folder with labeled photos that were all read
    And a subfolder that <state>
    When I open the details
    Then they say not to move the folder yet, and how many folders that is about

    Examples:
      | state                         |
      | was never completely indexed  |
      | still has to be indexed       |
      | couldn't be read              |

  @domain @ui
  Scenario Outline: What doesn't move along
    Given an open folder that is safe to move
    And <something about it>
    When I open the details
    Then they also say that <what stays>

    Examples:
      | something about it                                               | what stays                                                          |
      | the folder, or one inside it, has a color label of its own       | the color label doesn't move along to another folder                |
      | a smart collection has a rule about it, or about one inside it   | the smart collection keeps its rule about the old place or name     |
      | a smart collection has a rule about a path with the folder's name | the smart collection keeps its rule about the old place or name    |

  @domain @ui
  Scenario: Only the folder has something
    Given an open folder with a color label of its own, but without labeled photos
    When I open the details
    Then they say only that this color label doesn't move along to another folder

  @domain @ui
  Scenario: An empty folder has nothing to recognize it by
    Given an open folder with a color label of its own, but without any photo in it or in a folder inside
    When I open the details
    Then they say that this color label doesn't move along if I move or rename the folder

  @domain @ui
  Scenario: A folder without labeled photos
    Given an open folder without any label, rating or keyword on its photos
    And neither it nor a folder inside it has a color label or a smart collection about it
    When I open the details
    Then they say nothing about moving it

  @services @ui
  Scenario: Read Them Now
    Given an open folder with labeled photos that weren't read yet
    When I choose Read Them Now
    Then its photos are read before all others, except thumbnails in view
    And the number in the details goes down
    And it goes on when I close the window

  @services
  Scenario: Read Them Now reads only for this folder
    Given an open folder with labeled photos that weren't read yet
    And other folders that weren't checked for a long time, with new photos and unread labeled ones
    When I choose Read Them Now
    Then only its own labeled photos are read, and others of the library with the same size
    And the other folders are only listed

  @services
  Scenario: A second folder comes next
    Given a folder whose photos are being read because I chose Read Them Now
    When I choose the same in another folder
    Then its photos are read right after those of the first one

  @ui
  Scenario: The NAS is away
    Given an open folder with labeled photos that weren't read yet
    And the volume isn't mounted
    When I open the details
    Then Read Them Now is gray, and beside it stands that I have to connect the volume

  @persistence @ui
  Scenario: Finding out never holds me up
    Given a library with 3,500,000 photos and the root folder open
    When I open the details
    Then chidori counts in the background, and only while they are open
