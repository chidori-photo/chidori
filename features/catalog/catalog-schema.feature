Feature: Catalog schema
  The local catalog persists volumes, one root folder, folders with index
  state, media items and the indexes needed for fast browsing.

  @persistence
  Scenario: A catalog holds one root folder
    Given an empty catalog
    When I add a root folder on a volume
    Then the catalog has one root folder
    And adding a second root folder is rejected
    And deleting the root folder is refused

  @persistence
  Scenario: The catalog number is the number of its newest migration
    When this version of chidori opens a new catalog
    Then the catalog's migrations are numbered from 1 without gaps
    And the last one has the catalog number that this version shows

  @persistence
  Scenario: Folders and media items belong to the root folder's volume
    Given a catalog whose root folder is on one volume
    When I add a folder or media item claiming another volume
    Then it is rejected
    And a media item without a known folder is rejected too

  @persistence
  Scenario: Folder paths are unique per volume and carry an index state
    Given a catalog with a root folder and its folders
    When I add a folder with a canonical path already present on the volume
    Then the duplicate is rejected
    When I give a folder an index state outside notIndexed, indexing, indexed or stale
    Then the invalid state is rejected

  @persistence
  Scenario: Media items record their kind and technical metadata
    Given a catalog with a volume and folder
    When I add photo, video and unsupported media items
    Then all are accepted
    And an unknown kind or invalid technical metadata is rejected
    And duplicate content fingerprints are allowed while duplicate canonical paths are rejected

  @persistence
  Scenario Outline: A file only has details that fit its kind
    Given a folder with a <kind>
    When <details> would be recorded for it
    Then the change is rejected
    And I can still open the folder

    Examples:
      | kind             | details                                            |
      | photo            | a duration or codec                                |
      | video            | an orientation                                     |
      | unsupported file | a date, size, orientation, duration or codec       |

  @persistence
  Scenario: A new media item is neither missing nor provisional
    When I add a media item
    Then it is neither missing nor provisional
    And any other value for the two marks is rejected

  @persistence
  Scenario: A new photo can take the place of a missing one
    Given a catalog with a missing item
    When a present item with the same path is added
    Then both are kept
    But two present items can't share a path

  @persistence
  Scenario: A folder's failure and missing mark must fit its index state
    Given a folder that is being indexed or is indexed
    When it is recorded as failed or missing
    Then the change is rejected
    And the root folder can never be missing

  @persistence
  Scenario: A script can't put anything present inside a missing folder
    Given a catalog with a missing folder
    When a script adds a present item or folder to it, moves one into it, or marks one in it as present
    And when it marks a folder as missing while something in it is present
    Then the catalog refuses
    But missing items and folders can be added to a missing folder

  @persistence
  Scenario: A script can't delete a photo that has keywords
    Given a photo with a keyword and without a label or rating
    And a connection that doesn't check foreign keys
    When it deletes the photo
    Then the catalog refuses, and the photo keeps its keyword

  @persistence
  Scenario: Items for matching are found without reading all
    Given a catalog with media items
    Then finding new photos with a fingerprint and items by file size each use an index
    And no index holds the other new photos

  @persistence
  Scenario: Chosen folders can be counted without reading all folders
    Given a catalog with chosen and other folders
    When I count the chosen folders by index state
    Then only an index is read

  @persistence
  Scenario: The ID of a deleted media item is never used again
    Given a catalog with a media item
    When it is deleted and another one is added
    Then the new one has an ID that was never used

  @persistence
  Scenario: Updating chidori keeps my catalog
    Given a catalog of the release before, with color labels, missing photos and folders, and an unfinished index job
    When I open it with this version
    Then everything is still there
    And only folders that were never completely indexed look as if they may have unknown subfolders
    And my photos can have keywords, also the missing ones
    And deleting a photo with a color label or rating, or a folder with a color label, is refused, also a missing one

  @persistence
  Scenario: An update puts labels of replaced photos back on their photo
    Given a catalog of release 0.0.6 with a labeled item that shows another photo than the labeled one
    When I open it with this version of chidori
    Then the labeled photo is a missing item with its label
    And the photo that is there now is a new item without a label
    And everything else is unchanged

  @persistence
  Scenario: An update marks everything inside a missing folder as missing
    Given a catalog of release 0.1.9 with photos and folders that look present inside a missing folder
    When I open it with this version of chidori
    Then all of them are missing, at every level
    And they keep their color labels and keywords
    And everything outside the folder is unchanged
    And an unfinished index job can go on

  @services
  Scenario Outline: A scheduled rescan works after such an update
    Given a catalog of release 0.1.9 with photos and folders that look present inside a missing folder
    And the folder <is> on the NAS
    When I open it with this version of chidori
    And a scheduled rescan runs
    Then the photos inside the folder are <result>, with their color labels and keywords

    Examples:
      | is         | result      |
      | is back    | there again |
      | isn't back | missing     |

  @persistence
  Scenario: An update leaves photos that look present inside a missing folder as they are
    Given a catalog of release 0.2.40 with photos and folders that look present inside a missing folder
    When I open it with this version of chidori
    Then everything is unchanged
    And those photos can still be labeled, rated and given keywords

  @persistence
  Scenario: Only a catalog of an older version is updated
    When I open a catalog of the release before
    Then chidori says that it updates the catalog, before it begins
    But it doesn't say so for a new catalog, or for one that is up to date

  @persistence
  Scenario: An update that is cut short leaves my catalog as it was
    Given a catalog of the release before
    When chidori crashes or fails while it updates the catalog
    Then the catalog is still the one of the release before, with everything in it
    And opening it again finishes the update

  @persistence
  Scenario: A catalog with unknown changes is refused and left alone
    Given a catalog that a newer version of chidori changed
    And that version was closed normally or stopped by a crash
    When I open the catalog with this version
    Then it is refused because of the unknown changes
    And the catalog and the files next to it stay exactly as they were

  @persistence
  Scenario: A catalog from before the first release is refused and left alone
    Given a catalog that an early development version of chidori made
    When I open the catalog with this version
    Then it is refused because of the unknown changes
    And the catalog and the files next to it stay exactly as they were

  @persistence
  Scenario: A catalog change that never finished doesn't lock me out
    Given a newer version of chidori crashed while it was changing the catalog
    When I open the catalog with this version
    Then the unfinished change is undone and the catalog opens
