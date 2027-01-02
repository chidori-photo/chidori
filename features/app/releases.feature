Feature: Releases
  `just release` turns the latest main into the chidori I use every day. Going
  back must always be possible, and my labels must never be at risk.

  @ui
  Scenario: I can see which version I use
    Given version 0.3.1 is installed and its newest catalog change is number 16
    When I open the About window
    Then it says "Version 0.3.1" and when that was made, in my Mac's own format
    And it says "Catalog v16, as in the names of backups"
    And "What's New in 0.3.1" opens the page of that version on GitHub

  @ui
  Scenario: An older version doesn't know when it was made
    Given a version is installed that was released without its date
    When I open the About window
    Then it leaves out the date and shows everything else

  @ui
  Scenario: A development build doesn't claim a version
    When I open the About window of a development build
    Then it says "Development build" and its catalog number
    And it has neither a date nor a link

  @scripts
  Scenario: Releasing a new version
    Given an installed version with a catalog
    When I release a newer version
    Then the new version is installed, with chidori's icon, which follows the icon style that I chose in macOS
    And it knows when it was made
    And the version it replaced is kept with a backup of the catalog
    And the crash symbols of the new version are kept for when it is replaced
    And the commit is tagged and has a GitHub release

  @scripts
  Scenario: The first release
    Given chidori isn't installed and there is no catalog
    When I release version 0.0.1
    Then it is installed without a backup

  @scripts
  Scenario: Releasing without choosing a number
    Given the newest version is 0.0.9
    When I release without a number
    Then version 0.0.10 is installed
    And releasing again without a new commit installs nothing

  @scripts
  Scenario: Something isn't ready for a release
    When I release from a changed checkout, or from a commit that isn't the latest main
    Or with a version that isn't newer than every earlier one
    Or without the certificate that signs every release
    Then it tells me what is wrong and changes nothing

  @scripts
  Scenario: A release fails before the new version is installed
    Given an installed version with a catalog and kept versions
    When checking, building, signing, backing up or installing fails
    Then the installed version, its catalog, its crash symbols and the kept versions are as before

  @scripts
  Scenario: The catalog of the installed chidori isn't found
    Given chidori is installed, but its catalog isn't where the app has it
    When I release a newer version
    Then it tells me where it looked and what to do
    And nothing is built, installed or tagged

  @scripts
  Scenario Outline: The catalog of the installed chidori is no longer one
    Given chidori is installed, but the file of its catalog <has a problem>
    When I release a newer version
    Then it tells me so and what to do
    And the file and the changes that SQLite kept next to it are unchanged
    And nothing is built, installed or tagged

    Examples:
      | has a problem                             |
      | is empty                                  |
      | is a database without a catalog in it     |
      | is damaged                                |

  @scripts
  Scenario: chidori is open
    Given my installed chidori is open
    When I release a newer version
    Then I am asked to quit it before the backup is made

  @scripts
  Scenario: Only publishing failed
    Given a release was installed, but tagging it or creating the GitHub release failed
    When I release the same version from the same commit again
    Then only the missing part is done
    And nothing is built, backed up or installed again

  @scripts
  Scenario: Only the three previous versions are kept
    Given three kept versions, and the catalog never changed
    When I release a newer version
    Then the version it replaced and the two newest others are kept
    And only the app, the backups and the crash symbols of the oldest one are removed

  @scripts
  Scenario: The last version before a change of the catalog is kept longer
    Given a release changed the catalog, and many others followed that didn't
    When I release a newer version
    Then the last version before that change is still kept, with its backup of the catalog
    And after going back, that is the version with the newest backup from before the change
    But once two later releases have changed the catalog too, it is removed like any other

  @scripts
  Scenario: A release after going back
    Given I went back to the oldest kept version
    When I release a newer version
    Then the version I went back to is kept with a new backup and its crash symbols

  @scripts
  Scenario: Crash symbols of another version
    Given the crash symbols kept for the installed version belong to another one
    When I release a newer version
    Then it is installed, and tells me that it removed those crash symbols
    And the version it replaced is kept without them
