Feature: Missing files and folders
  When a photo or folder is gone from the NAS, chidori keeps it and everything I
  added to it, in case it comes back. It must be sure that it is really gone:
  during an outage, or if the NAS answers wrongly, good photos stay as they are.

  @services
  Scenario Outline: A deleted photo is shown as missing
    Given an indexed photo with a color label
    When it is deleted on the NAS and <check>
    Then it is shown as missing with its color label and date added
    And nothing else changes

    Examples:
      | check                       |
      | its folder is indexed again |
      | its folder is rescanned     |

  @services
  Scenario: A deleted folder takes everything inside it along
    Given an indexed folder with 1,000 photos and a subfolder
    When it is deleted on the NAS, and the folder above it is indexed again or rescanned
    Then the folder, its subfolder and all photos are missing
    And only one name was looked up on the NAS
    When the folder is back with the same photos
    Then everything is as before, with IDs, color labels, dates added and random order

  @services
  Scenario Outline: A label doesn't wait until everything in a deleted folder is missing
    Given an indexed folder with thousands of photos and subfolders
    When it is deleted on the NAS, and <finder> finds that out
    And I set a label meanwhile
    Then the label is saved after a few hundred photos and folders, not once all of them are missing

    Examples:
      | finder                               |
      | a check of the folder above it       |
      | an index job for the folder above it |
      | opening the folder itself            |

  @services
  Scenario: chidori quits while a deleted folder goes missing
    Given an indexed folder with photos and subfolders was deleted on the NAS
    When chidori quits before everything in it is missing, and a later check runs
    Then the folder and everything inside it are missing, as if chidori hadn't quit

  @services
  Scenario Outline: Something else goes before a deleted folder that goes missing
    Given a large folder that was deleted on the NAS goes missing
    When <something happens>
    Then that doesn't wait until everything in the folder is missing
    And the next check or index job marks what is left

    Examples:
      | something happens     |
      | I open another folder |
      | I pause indexing      |

  @services
  Scenario: A folder that moved into another one keeps its labels although chidori quit
    Given an indexed folder with labeled photos was moved into another folder on the NAS
    When chidori quits before everything in the old place is missing
    And later checks find the new place
    Then each photo there has its label

  @services
  Scenario: A folder is back before everything in it went missing
    Given chidori quit before everything in a deleted folder was missing
    When the folder is back with the same photos, and the next check runs
    Then no photo is missing

  @services
  Scenario: I expand a deleted folder while it goes missing
    Given a deleted folder of which only a part is missing yet
    When expanding a folder in it adds a subfolder that the NAS had listed before
    Then that subfolder is missing in the end, too

  @services
  Scenario: Damaged folder data is noticed before a folder goes missing
    Given a folder that was deleted on the NAS, and the catalog's data about a folder inside it is damaged
    When a check finds out that it is gone
    Then that is refused as invalid stored data
    And nothing is missing

  @services
  Scenario: Opening a deleted folder shows it as missing
    Given an indexed folder that was deleted on the NAS
    When I open it
    Then the folder and its photos are shown as missing
    And I see no error

  @services
  Scenario Outline: A folder that I renamed outside chidori keeps its label and photos
    Given an indexed folder with a color label, labeled photos and folders inside
    When it gets another name on the NAS, and <what happens>
    Then soon it has the new name, and still its label and its photos
    And nothing was shown as missing, and no photo's details were read again

    Examples:
      | what happens                               |
      | chidori checks for changes                 |
      | I check the folder for changes             |
      | I open the folder above it                 |
      | I open it, where it still has the old name |
      | I open a folder inside it                  |

  @services
  Scenario: Copies in a renamed folder keep their own labels
    Given a folder with two exact copies, one labeled red and one labeled green
    When the folder gets another name outside chidori, and chidori checks it
    Then each copy still has its own label

  @services
  Scenario: Another folder with the same names gets no labels
    Given a folder with labeled photos was deleted
    And a new folder next to it has files with the same names, sizes and times, but other photos
    When chidori checks the folder above
    Then none of the new photos has a label, and the labels are still with the missing ones

  @services
  Scenario: A copy elsewhere takes no label from a renamed folder
    Given a folder with a labeled photo got another name outside chidori
    And there is a new copy of that photo in another folder
    When chidori checks only that other folder
    Then the photo in the renamed folder keeps its label, and the copy has none

  @services
  Scenario: A large renamed folder holds up no check although I keep opening folders
    Given a renamed folder with many labeled photos
    When I open other folders again and again while chidori compares it
    Then chidori checks the other folders, and no label is missing meanwhile
    And the folder gets its new name once chidori has the time to compare it

  @services
  Scenario: A renamed folder doesn't wait forever
    Given a renamed folder that chidori hasn't got done comparing for a day
    When chidori checks the folder above it again
    Then the old name is missing with its labels, and the new name is shown as not indexed

  @services
  Scenario: A renamed folder with a labeled photo that was never read leaves the old one behind
    Given an indexed folder with a labeled photo that was never read for recognizing it
    When it is renamed on the NAS and chidori checks for changes
    Then the old name is missing and keeps its color labels
    And the new name is shown as not indexed

  @ui
  Scenario: The open folder gets its new name in place
    Given an open folder with a selected photo
    When it gets another name outside chidori, and I open it again
    Then it has the new name soon, and the photo is still selected
    And it is open again after I quit and open chidori

  @ui
  Scenario: chidori says which smart collections a rename changes
    Given a smart collection for paths that contain "Rome", and a folder "Rome 2019" with photos
    When the folder gets the name "Italy 2019" outside chidori, and chidori notices
    Then a message names "Rome 2019", "Italy 2019" and that smart collection, and how many fewer photos it finds
    And I can open the smart collection or edit its rules from the message
    And the message is gone once I dismiss it
    And chidori has changed no smart collection

  @ui
  Scenario: The message about smart collections tells only what is new and still true
    Given a message about smart collections and a renamed folder, which I dismissed
    When another folder gets another name outside chidori, and chidori notices
    Then a message names only that folder, and only smart collections that find fewer photos because of it
    And the message is gone once I change the rules so that they find those photos again

  @ui
  Scenario: A smart collection that I make after a rename has lost nothing to it
    Given a folder that got another name outside chidori
    When I make or duplicate a smart collection with a rule for the old name
    Then chidori doesn't name it as one that finds fewer photos
    But a later rename that takes photos from it names it for those

  @services
  Scenario: A rename isn't forgotten if the check ends early
    Given a folder that got another name outside chidori
    When a check gives it that name and then loses the NAS
    Then chidori still says which smart collections find fewer photos

  @services
  Scenario: Only smart collections that find fewer photos are named
    Given smart collections with rules about paths, some of which use others or leave photos out
    When a folder gets another name, with a renamed folder inside it
    Then those that find fewer photos are named
    And those that find as many or more aren't
    And only the folder whose new name takes photos from them is named for it, not one inside it

  @services
  Scenario: A file has the name of a folder, or the other way round
    Given an indexed folder and an indexed photo
    When something of the other kind has their names on the NAS
    Then the old folder and the old photo are missing
    And the new ones are shown next to them

  @services
  Scenario: A folder deleted while it is indexed doesn't hold up indexing
    Given indexing found a folder with known folders in every state inside it
    When the folder is deleted before indexing reaches it
    Then it and everything inside it are missing, and nothing is shown as indexing
    And the other folders are indexed and indexing completes

  @services
  Scenario Outline: Nothing is there inside a missing folder
    Given a missing folder with a photo and a subfolder
    When something tries to save <what> there
    Then it is refused and nothing changes
    When the folder is found again
    Then it can be saved

    Examples:
      | what                                              |
      | a new subfolder                                   |
      | the subfolder as found again                      |
      | a new photo                                       |
      | the photo as found again                          |
      | a photo from another folder that was moved there  |

  @services
  Scenario: A folder goes missing while I choose a new one inside it
    Given I choose a new folder for indexing
    When chidori notices at the same moment that the folder above it is missing
    Then I am told to check for changes first
    And nothing is added or indexed

  @services
  Scenario: The root folder is never missing
    Given the root folder can't be found
    When it is indexed or rescanned
    Then I see that the volume disconnected
    And nothing is missing

  @services
  Scenario Outline: Photos that may still be there don't go missing
    Given indexed photos
    When their folder is indexed again or rescanned, and <problem>
    Then no photo and no folder is missing
    And <result>

    Examples:
      | problem                                               | result                               |
      | the NAS lists it as empty, although the photos exist  | everything stays indexed             |
      | the NAS disconnects before, while or after it looks   | I see that the volume disconnected   |
      | looking up a deleted photo fails                      | the next rescan tries again          |
      | looking up a deleted photo takes more than 5 seconds  | the next rescan tries again          |
      | looking up a deleted photo gets no answer             | the next rescan tries again          |
      | I pause while deleted photos are looked up            | resuming indexing finds them missing |
      | no other photo can show that the NAS answers          | the next rescan tries again          |

  @services
  Scenario Outline: A file whose size or date the NAS doesn't say changes nothing
    Given a photo with a red label
    When its folder is indexed again or rescanned, and the NAS doesn't say <detail>
    Then the photo is neither missing nor changed, and keeps its label
    And the same holds if I copied it to another folder

    Examples:
      | detail              |
      | how large it is     |
      | when it was changed |

  @services
  Scenario: A new file is added once its size and date are known
    Given a new file whose size or date the NAS doesn't say
    When its folder is indexed or rescanned
    Then the other new files are added, but not this one
    When the NAS says both and a scheduled rescan runs
    Then the file is added too

  @services
  Scenario: An unknown size or date can be a sign of an outage
    Given a photo whose size the NAS doesn't say
    When its folder is indexed again or rescanned, and the NAS no longer answers
    Then I see that the volume disconnected

  @services
  Scenario: A new photo with a repeated name doesn't get the old color label
    Given a missing photo IMG_0001.JPG with a color label
    When another photo with that name appears in its folder
    Then it is shown next to the missing one, without a color label
    When the old photo is back in its place
    Then the old one is shown with its color label
    And the other one is missing

  @domain
  Scenario Outline: A missing photo comes back only as the same file
    Given a missing photo
    When a file with its name has <difference>
    Then it <result>

    Examples:
      | difference                                               | result               |
      | the same size and modification time                      | is that photo again  |
      | a modification time that differs by less than its second | is that photo again  |
      | another size                                             | is a new photo       |
      | another modification time                                | is a new photo       |

  @services
  Scenario: Two folders whose names differ only by case are deleted
    Given an indexed folder that also exists in another spelling
    When both are deleted on the NAS and a scheduled rescan runs
    Then the folder is missing, and later rescans don't bring it back

  @services
  Scenario: A folder comes back with other contents
    Given a missing folder with photos and subfolders
    When it is back with one photo unchanged, one changed, one new and one gone
    Then the unchanged photo is back with its color label
    And the changed and the new one are new photos
    And what is still gone stays missing

  @services
  Scenario Outline: Folders come back even if checking them was cut off
    Given two missing folders with photos are back on the NAS
    When <finder> finds them, but <interruption> before both are checked
    And a later scheduled rescan runs undisturbed
    Then both folders and their photos are back with their color labels

    Examples:
      | finder                        | interruption          |
      | a scheduled rescan            | the NAS disconnects   |
      | a scheduled rescan            | I open another folder |
      | opening the folder they're in | the NAS disconnects   |

  @services
  Scenario: A folder that can't be read doesn't hold up others that are back
    Given three missing folders are back on the NAS, but one can't be read
    When a scheduled rescan runs
    Then the other two are back with their photos
    And every later scheduled rescan tries the third one once
    When it can be read again and a scheduled rescan runs
    Then it is back with its photos too

  @services
  Scenario: A renamed photo keeps its color label even if the NAS was slow
    Given a photo was renamed and its old name can't be looked up
    When a scheduled rescan runs
    Then both names are shown
    When the next scheduled rescan can look it up
    Then only the new name is shown, with the color label

  @ui
  Scenario: The folder tree shows missing folders only if there is something to keep
    Given missing folders
    Then those that have photos or a color label, or contain a folder that does, are shown as "Missing"
    And VoiceOver reads that too
    And the others are hidden

  @ui
  Scenario: A missing folder can be opened but not indexed
    Given a missing folder with photos
    When I open it
    Then I see its missing photos and that the folder is no longer on the NAS
    And nothing is read from the NAS and there is no button to index it
    And choosing it or a folder inside it for indexing tells me to check for changes first

  @ui
  Scenario: I can check for changes while my only indexed folder is missing
    Given the only indexed folder was deleted on the NAS
    And it is shown as "Missing"
    When it is back
    Then I can choose Check for Changes
    And the folder is shown as indexed again

  @services
  Scenario: Renaming an indexed and hashed folder keeps the identity of photos inside
    Given an indexed folder with a labeled and fingerprinted photo
    When the folder is renamed on the NAS
    And chidori checks for changes, or indexes the folder above and then checks
    Then the photo keeps its ID, color label and date added
    And no missing item for it remains
