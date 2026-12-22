Feature: Catalog backups
  My labels are only in the catalog on this Mac. chidori copies it to the NAS
  every day, so that a broken disk doesn't lose them.

  @domain @services
  Scenario: chidori backs up the catalog every day
    Given a library on the NAS
    When I use chidori for several days without quitting it
    Then there is a new backup for each day in "chidori backups" at the top of the NAS volume
    And only the five newest backups are kept

  @services
  Scenario: The NAS was away when a backup was due
    Given the NAS isn't connected and a backup is due
    When the NAS is back
    Then the backup is made within minutes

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
  Scenario: The catalog is damaged
    When the copy of the catalog doesn't pass its check
    Then nothing is sent to the NAS and I am told

  @filesystem
  Scenario: The volume's folder exists on the Mac without the NAS behind it
    When a backup is due
    Then nothing is written into that folder

  @domain @services
  Scenario: I keep files of my own next to the backups
    Given files and folders in "chidori backups" that chidori didn't make
    When old backups are removed
    Then my files and folders are still there

  @domain @services
  Scenario: The Mac's clock was wrong
    Given backups with a time in the future
    When chidori makes a new backup
    Then the new backup is kept
    And those with a time in the future are the first to be removed

  @ui
  Scenario: I see the last backup and make one myself
    When I open the Settings window
    Then I see when the last backup was made
    When I choose Back Up Now
    Then a backup is made and its time is shown

  @ui
  Scenario: A backup failed
    When a backup fails
    Then I am told what happened and what to do
    But a NAS that is only away for a while isn't reported in the status bar

  @domain @ui
  Scenario: There has been no backup for days
    Given the last backup is older than three days, or there is none after a day
    Then the status bar says so
    And I can go on using chidori

  @ui
  Scenario: A development build never writes to the NAS
    When I use a development build
    Then it makes no backups
    And the Settings window says so
