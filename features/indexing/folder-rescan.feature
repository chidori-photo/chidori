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
    Then the missing item is adopted at the new path with its ID, random key and date added preserved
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
