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
  Scenario: Rescans require an indexed folder and mark it stale on failure
    Given a not-indexed folder
    When I rescan it
    Then it fails with an index state conflict
    Given an indexed folder whose volume is not mounted
    When I rescan it
    Then it fails as volume unavailable and the folder is marked stale without losing items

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
  Scenario: A replaced photo that goes missing is matched by its first fingerprint
    Given a labeled photo with a fingerprint
    When another photo replaces it under the same name
    And it is rescanned, then the replacement disappears and the first photo appears elsewhere
    And the folders are rescanned for scheduled work
    Then the label follows the first photo to its new path

  @services
  Scenario: Correcting capture dates with exiftool keeps labels off the backup
    Given a labeled photo with a fingerprint and a capture date
    When its capture date is corrected and a backup with the original bytes is left under the _original name
    And the folder is rescanned for scheduled work
    Then the label stays on the corrected photo
    And the backup becomes an ordinary item without a label

  @services
  Scenario: Editing a photo in another app keeps its label with a copy elsewhere
    Given a labeled photo with a fingerprint and a copy of it in another folder
    When the photo is edited under the same name with the same capture date
    And the folders are rescanned for scheduled work
    Then the label stays on the edited photo
    And the copy stays an ordinary item without a label

  @services
  Scenario: A label I set while photos are matched is kept
    Given a labeled photo that was moved to another folder
    And a scheduled rescan that is about to match it with the new item there
    When I give the new item another color label
    Then both items keep their own labels

  @services
  Scenario: Changing the label of a replaced photo keeps it there
    Given a labeled photo that another photo replaced under the same name
    When I change its label while chidori reads its folder
    And the first photo is found elsewhere
    Then the label stays on the photo I saw
    And the first photo has no label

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
    Then the label stays there for now
    When the file can be read and is another photo, and the first photo is found elsewhere
    Then the label follows the first photo

  @services
  Scenario: A photo that is gone is still a photo after an unreadable replacement
    Given a labeled photo or video that is replaced by a file that can't be read yet
    When that file disappears too
    Then the missing item has the kind and capture date of the earlier photo or video

  @services
  Scenario: A label I set for a photo that has moved since is refused
    Given a labeled photo in my inbox that was moved to another folder and replaced under the same name
    And a rescan that recognized it, which the window doesn't show yet
    When I set or clear the label that the window shows
    Then nothing changes
    And the moved photo keeps its label

  @services
  Scenario: The original keeps its label when it is back in its place
    Given a labeled photo that another photo replaced under the same name
    When the original is put back and a copy of it appears in another folder
    And only the folder of the copy is rescanned for scheduled work
    Then the original keeps its label
    And the copy has no label

  @services
  Scenario Outline: A label waits while the file in the old place isn't known
    Given a labeled photo that another photo replaced under the same name
    And the first photo is found in another folder
    When the file in the old place <state>
    Then the label stays there until a later rescan knows that file

    Examples:
      | state                   |
      | has changed again      |
      | is gone                |
      | can't be looked up     |
      | has no fingerprint yet |

  @services
  Scenario Outline: A photo that is replaced while it is checked doesn't pass its label on
    Given a labeled photo without a fingerprint
    And a scheduled rescan that has listed its folder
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
    Given a labeled photo with a fingerprint
    When its modification time on the NAS differs by less than a second
    And I open its folder, and it is rescanned for scheduled work twice
    Then nothing is read from the photo again
    And nothing about it changes

  @services
  Scenario: Labels never move to a photo I didn't give them to
    Given photos that are moved, copied, edited, renamed, replaced, put back and relabeled in any order
    And a window that sometimes shows an older state than the catalog
    And photos that are replaced while a rescan reads them
    And rescans that are stopped or reach their limit at any point
    Then every label is still there
    And every label belongs to a photo that I gave it to
    And a label only leaves a photo for a copy if the photo got another capture date
