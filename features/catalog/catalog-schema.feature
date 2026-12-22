Feature: Catalog schema
  The local catalog persists volumes, one root folder, folders with index
  state, media items and the indexes needed for fast random-order browsing.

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
    Then the cross-volume row is rejected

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
    And an unknown kind, a negative random key or invalid technical metadata is rejected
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
  Scenario: Random-order queries use the catalog indexes
    Given a catalog with media items
    When I ask SQLite for the plan of a catalog-wide random page
    Then the plan uses the covering random-key index
    When I ask for the plan of a folder random page
    Then the plan uses the covering folder-random-key index

  @persistence
  Scenario: Schema v3 adds a present-by-default missing flag
    Given a version 2 catalog with an existing media item
    When the catalog is opened and migrated
    Then the existing media item is present
    And stored rows with a missing flag other than present or missing fail validation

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
  Scenario: Schema v8 keeps every item
    Given a version 7 catalog with items and color labels
    When the catalog is opened and migrated
    Then the items keep their IDs, details and labels
    And the ID of a deleted item is never used again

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
