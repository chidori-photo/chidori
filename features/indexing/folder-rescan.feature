Feature: Folder rescan for external changes
  Rescanning an indexed folder picks up added, changed, restored and missing
  files without deleting missing identity. Folder-open rescans defer hashing
  so opening a folder never blocks; scheduled rescans backfill quick
  fingerprints and auto-adopt only unambiguous one-to-one renames or moves.

  @services
  Scenario: Folder-open rescan detects added, changed, restored and missing items without hashing
    Given an indexed folder with present and missing catalog items
    And disk entries with an unchanged file, a changed file, a restored path, new files, junk, a symlink and a new child folder
    When I rescan the folder for folder-open
    Then unchanged files are skipped without decoding
    And changed files and restored missing paths keep identity and update metadata
    And new files become new items with photo, video or unsupported kinds
    And files that are gone from the NAS become missing without losing identity or fingerprints
    And the new child folder is registered as not indexed
    And the quick content hasher is never called
    And repeating the folder-open rescan is idempotent

  # What counts as gone or restored: missing-files-and-folders.feature.
  @services
  Scenario Outline: Folder-open rescan reports what changed
    Given an indexed folder with a present and a missing catalog item
    And <change> on disk outside chidori
    When I rescan the folder for folder-open
    Then the report says items changed: <items>
    And the report says subfolders were added: <subfolders>

    Examples:
      | change                                      | items | subfolders |
      | nothing                                     | no    | no         |
      | an added file                               | yes   | no         |
      | a changed file                              | yes   | no         |
      | a file gone missing                         | yes   | no         |
      | a restored file with the same size and date | yes   | no         |
      | a new subfolder                             | no    | yes        |

  @services
  Scenario: Scheduled rescan backfills fingerprints and adopts unambiguous renames
    Given an indexed folder with present items lacking fingerprints and a new file
    When I rescan the folder for scheduled work
    Then present and new items receive quick fingerprints
    Given a missing item with a cached fingerprint and a new path with matching content
    When I rescan the folder for scheduled work
    Then the missing item is adopted at the new path with its ID and date added preserved
    And the new path stores the matched fingerprint

  @services
  Scenario: Folder-open rescan defers rename matching until a scheduled rescan
    Given a missing catalog item with a cached fingerprint and a new path with the same content
    When I rescan the folder for folder-open
    Then the missing item stays missing and the new path becomes a provisional new item without hashing
    When I later rescan the folder for scheduled work
    Then the missing item is adopted at the new path and the provisional item is removed

  @services
  Scenario: A transient hashing failure does not prevent later rename adoption
    Given a missing catalog item with a cached fingerprint and a new path whose hash fails
    When I rescan the folder for scheduled work
    Then the new path becomes a provisional item
    When I rescan the folder for scheduled work again and hashing succeeds
    Then the missing item is adopted at the new path and the provisional item is removed

  @services
  Scenario: Ambiguous duplicate content stays missing and new paths become new items
    Given two missing items and two new paths with the same content fingerprint
    When I rescan the folder for scheduled work
    Then neither missing item is adopted
    And both new paths become distinct new items with their fingerprints

  @services
  Scenario: Rescans only check folders that were completely indexed before
    Given a not-indexed folder, or one that is stale because indexing it never finished
    When I rescan it
    Then it fails with an index state conflict, and nothing is read
    Given a stale folder that was completely indexed before
    When I rescan it
    Then its changes are found, and it is indexed again

  @services
  Scenario Outline: Only a failure of the folder itself makes it stale
    Given an indexed folder
    When a rescan ends because <reason>, whether I opened the folder or all are checked
    Then the folder is <state>, and nothing in it is lost

    Examples:
      | reason                   | state         |
      | the volume isn't mounted | still indexed |
      | the NAS doesn't answer   | still indexed |
      | it is stopped            | still indexed |
      | the folder can't be read | stale         |

  @services
  Scenario Outline: Chidori can't save that a folder couldn't be read
    Given an indexed folder that can't be read anymore
    And the catalog can't be changed because <reason>
    When I open the folder, check it for changes or check all folders
    Then the check ends and says that it failed
    And the folder doesn't count as checked
    And nothing starts again by itself for a day
    When the catalog can be changed again and I check for changes
    Then the folder is stale

    Examples:
      | reason                 |
      | the Mac's disk is full |
      | it is damaged          |

  @services
  Scenario: Another check takes over while a folder can't be read
    Given a check that waits for a folder that can't be read
    When another check takes over
    Then the first one says nothing about the folder
    And it tries the folder again when it goes on

  @services
  Scenario: A photo that couldn't be read is tried again
    Given a photo shown as an unsupported file because reading it failed once
    When it can be read again and a scheduled rescan runs
    Then it is shown as a photo with its details
    And it keeps its place in the random order and its date added
    And if its name is spelled differently now, I see the new spelling

  @services
  Scenario: A damaged photo stays visible without slowing down browsing
    Given a damaged photo shown as an unsupported file
    When I open its folder
    Then the photo isn't read again
    When a scheduled rescan runs
    Then it is read once and still shown as an unsupported file

  @services
  Scenario Outline: Files of a format that chidori learned to show become photos
    Given a TIFF with a color label that an earlier version took for an unsupported file
    When <what happens>
    Then it is a photo with its details
    And it has its color label and the date it was added
    And nothing else in the folder has changed
    When another scheduled rescan runs
    Then the TIFF isn't read again

    Examples:
      | what happens                |
      | a scheduled rescan runs     |
      | I reindex its folder        |

  @services
  Scenario Outline: Videos keep what they have while the tool for videos is missing
    Given a video with <what it has>
    And the tool for videos is missing
    When <change> and a scheduled rescan runs
    Then the video still has <what it has>

    Examples:
      | what it has                   | change                                   |
      | a color label and a keyword   | another program saves it again unchanged |
      | a color label                 | it is moved to another folder            |
      | a color label                 | it swaps places with another video       |
      | its details, such as length   | it stays as it is                        |
      | its details, such as length   | it was missing and comes back unchanged  |

  @services @ui
  Scenario: Opening a folder without the tool for videos shows its new videos
    Given the tool for videos is missing
    And an indexed folder got new videos and photos outside chidori
    When I open the folder
    Then I see the photos, and the videos as unsupported files
    And a message says that the tool is missing
    When I open the folder again
    Then no message appears
    When the tool is back and the next check of all folders runs
    Then the videos are shown with their details

  @services
  Scenario Outline: One damaged file isn't a disconnect
    Given a file whose content can't be read
    And the NAS <answers>
    When a scheduled rescan runs
    Then <result>

    Examples:
      | answers        | result                                          |
      | still answers  | the rescan finishes and updates the other files |
      | doesn't answer | I see that the volume disconnected              |

  @services
  Scenario: A file moved between folders keeps its identity whichever folder is rescanned first
    Given two indexed folders, each with a labeled and fingerprinted photo
    When one photo is moved to the other folder outside chidori
    And I rescan the source folder and then the destination folder for scheduled work
    Then the photo in the destination folder keeps its ID, color label and date added
    And the same holds when I rescan the destination folder before the source folder

  @services
  Scenario: A file moved into a folder indexed later keeps its identity
    Given an indexed folder with a labeled and fingerprinted photo
    And an unindexed folder
    When the photo is moved to the unindexed folder
    And the folder is rescanned, then the new folder is indexed and rescanned for scheduled work
    Then the photo keeps its ID, color label and date added

  @services
  Scenario: An ambiguous move between duplicates is never matched
    Given two missing items and two new paths with the same content fingerprint in another folder
    When the folders are rescanned for scheduled work
    Then neither missing item is adopted
    And both new paths become distinct ordinary items

  @services
  Scenario: Refilling an inbox under repeated camera names keeps each label with its photo
    Given an indexed inbox with labeled and fingerprinted photos
    And another indexed folder
    When the old photos are moved to the other folder under the same names and new photos with the same names and other capture dates replace them
    And the folders are rescanned for scheduled work
    Then each label stays with the old photo in the other folder
    And the new photos are separate items without those labels

  @services
  Scenario: A new item with its own label is never discarded
    Given a missing item with a color label and a new path with the same content in another folder
    And the new item already has another color label
    When the folders are rescanned for scheduled work
    Then both items stay with their labels
    And when the new item is unlabeled the missing item takes over its path and keeps its ID

  @services
  Scenario Outline: A label stays with the photo I gave it to
    Given a labeled photo with a fingerprint
    When another photo with <date> takes its place under the same name
    And <check>
    Then the new photo has no label
    And the first photo is missing and has its label

    Examples:
      | date                 | check                 |
      | another capture date | an index job runs     |
      | the same one         | I open the folder     |
      | none                 | it is rescanned       |

  @services
  Scenario: A label follows its photo after several others took the name
    Given a labeled photo with a fingerprint
    When three more photos take its name, one after another
    Then none of them has the label
    When the first photo turns up in another folder under another name
    And the folders are rescanned for scheduled work
    Then it has its label, ID and date added

  @services
  Scenario: A photo that is put back is the same item again
    Given a labeled photo that another photo replaced
    When it is put back with its old size and modification time
    And an index job runs
    Then I see the same item with its label again
    And the other photo is missing if I labeled it, and gone if I didn't

  @services
  Scenario: Two labeled photos swap their names
    Given two labeled and fingerprinted photos in a folder
    When their names are swapped
    And the folder is rescanned for scheduled work
    Then each photo has its own label

  @services
  Scenario: A labeled photo is moved over another one
    Given a labeled and a photo without a label, both fingerprinted
    When the labeled one is moved to the place of the other
    And the folders are rescanned for scheduled work
    Then it has its label there

  @services
  Scenario: Only the time of a labeled photo changes
    Given a labeled photo with a fingerprint
    When its file gets another modification time
    And an index job runs, I open the folder, or it is rescanned for scheduled work
    Then it is the same item with its label
    But a photo without a fingerprint goes missing with its label

  @services
  Scenario: I label a photo that was just replaced
    Given a photo that I see, whose file was replaced a moment ago
    When I label it while chidori reads the folder
    Then the missing item has the label
    And the new photo doesn't have it

  @services
  Scenario: The volume disconnects while a replaced photo is read
    Given a labeled photo that another photo replaced
    When the volume disconnects before the new photo is read
    Then nothing about the labeled photo changes

  @services
  Scenario: Quitting during a rescan loses no label
    Given labeled photos that were moved and replaced
    When chidori quits after any write of a scheduled rescan
    Then every label is on the photo it was given to
    And the next rescan finishes the rest

  @services
  Scenario Outline: Saving new photos fails while a folder is checked
    Given an indexed folder with new photos
    When I open the folder or it is checked for changes, and saving what was read fails <how often>
    Then the check ends and says that it failed
    And of the photos that it has read, <result>
    And what the check found has only photos that are in the catalog
    When saving works again and the next check runs
    Then all new photos are in the catalog

    Examples:
      | how often  | result                 |
      | once       | all are in the catalog |
      | every time | none is in the catalog |

  @services
  Scenario: The NAS goes away, and what was read can't be saved
    Given a check that has read some of the new photos in a folder
    When the NAS goes away and the catalog can't be changed
    Then the check says that the volume disconnected
    And the next check reads these photos again

  @services
  Scenario: A photo is replaced between reading its details and its content
    When a photo is replaced while a scheduled rescan reads it
    Then its item never has the capture date of one and the fingerprint of the other

  @services
  Scenario: A label I set while photos are matched is kept
    Given a labeled photo that was moved to another folder
    And a scheduled rescan that is about to match it with the new item there
    When I give the new item another color label
    Then both items keep their own labels

  @services
  Scenario: Labeling the photo that replaced a labeled one
    Given a labeled photo that another photo replaced under the same name
    When I give the new photo another label
    And the first photo is found elsewhere
    Then both have their own label

  @services
  Scenario Outline: An interrupted rescan forgets nothing
    Given a labeled photo that other photos replaced under the same name
    And a scheduled rescan that <ends> right after reading the new photo
    When the first photo is found elsewhere by a later rescan
    Then the label follows the first photo

    Examples:
      | ends                      |
      | reaches the hashing limit |
      | is stopped                |
      | loses the connection      |

  @services
  Scenario: A photo that is still being copied doesn't take over a label
    Given a labeled photo that is replaced by a file that can't be read yet
    When a scheduled rescan runs
    Then the label is on the first photo, which is missing
    When the file can be read, and the first photo is found elsewhere
    Then the label follows the first photo

  @services
  Scenario: A labeled photo is first seen while it is still being copied
    Given a labeled and fingerprinted photo that is being moved to another folder
    And a check that sees only a part of it there
    When the file is complete
    And the folders are rescanned for scheduled work
    Then the photo has its label

  @services
  Scenario: A label I set for a photo that has moved since is refused
    Given a labeled photo in my inbox that was moved to another folder and replaced under the same name
    And a rescan that recognized it, which the window doesn't show yet
    When I set or clear the label that the window shows
    Then nothing changes
    And the moved photo keeps its label

  @services
  Scenario: The original is put back next to a copy
    Given a labeled photo that another photo replaced under the same name
    When the original is put back and a copy of it appears in another folder
    Then the original has its label again, whichever folder is checked first
    And the copy has none

  @services
  Scenario Outline: A photo that is replaced while it is checked doesn't pass its label on
    Given a labeled photo
    And a check that has listed its folder
    When another photo of the same size takes its place <when>
    And that photo is moved to another folder and found there by a later rescan
    Then my label stays with the first photo, which is missing
    And the other photo has no label

    Examples:
      | when                    |
      | before chidori reads it |
      | while chidori reads it  |

  @services
  Scenario: A file date that differs by less than a second is no change
    Given a photo without a label or keywords that has a fingerprint
    When its modification time on the NAS differs by less than a second
    And I open its folder, and it is rescanned for scheduled work twice
    Then nothing is read from the photo again
    And nothing about it changes

  @services
  Scenario Outline: The date of a labeled photo differs by less than a second
    Given a labeled photo with a fingerprint
    When its modification time on the NAS differs by less than a second
    And its folder is checked
    Then chidori reads the photo again
    And <result>

    Examples:
      | result                                                                              |
      | if it is the same photo, it has its label and isn't read again                      |
      | if it is another photo, that has no label, and the label stays with the missing one |
      | if it can't be read, nothing changes, and the next check tries it again             |

  @services
  Scenario: I open a folder while chidori looks for moved photos
    Given many new photos that a check compares with the missing ones
    When I open a folder
    Then the folder is checked at once
    And the other new photos are compared later

  @services
  Scenario: I give a moved photo a keyword while chidori looks for moved photos
    Given a labeled photo that was moved to another folder
    When I give the new item there a keyword while new photos are compared
    Then it is compared the next time
    And the photo has its label and the keyword
    And until then no missing photo with the same content takes its place

  @services
  Scenario: Quitting while copies are compared
    Given a labeled photo that is gone, and two new photos with the same content
    When chidori quits while it compares them
    Then neither of them gets the label after the next check

  @services
  Scenario: Labels, ratings and keywords never move to a photo I didn't give them to
    Given photos that are moved, copied, edited, renamed, replaced, put back and relabeled in any order
    And ratings and keywords that I give them and take away again
    And a window that sometimes shows an older state than the catalog
    And photos that are replaced while a check reads them
    And folders at three levels that are renamed and moved with everything inside them
    And checks that are stopped or reach their limit at any point
    Then every label, rating and keyword is still there
    And each is on exactly the content that I gave it to
