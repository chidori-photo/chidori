Feature: Explore folders before they are indexed
  The folder tree shows every folder of the library, not only the indexed ones.
  Expanding a folder looks for its subfolders on the NAS. That reads no photos
  and never waits for indexing.

  @services
  Scenario: Expanding a folder finds its subfolders
    Given a folder that isn't indexed, with subfolders, photos and hidden folders on the NAS
    When I expand it
    Then I see its subfolders as Not indexed, but not the hidden ones
    And nothing inside the subfolders was read
    And no photo is in the catalog

  @ui
  Scenario: Explore the whole library without indexing
    Given I just added the root folder
    When I expand the root folder and then a folder inside it
    Then I see the folders inside both
    And nothing is indexed

  @ui
  Scenario: Known folders are there at once
    Given I expanded a folder earlier
    When I open chidori again and expand the folder
    Then I see its known subfolders at once
    And new ones on the NAS appear a moment later

  @services
  Scenario: Expanding a folder again finds what changed
    Given a folder that isn't indexed, whose subfolders I have seen
    When a subfolder is added, renamed in case only, deleted or brought back on the NAS
    And I expand the folder again
    Then I see the change
    And folders I indexed stay indexed and keep their color labels

  @ui
  Scenario: The triangle shows whether there can be something inside
    Given a folder that was never listed
    Then I can expand it
    When I expand it and it has no subfolders
    Then its triangle goes away
    When a subfolder is added to it on the NAS and I expand the folder above it again
    Then I can expand it again and see the new subfolder

  @ui
  Scenario: Only expanding a folder myself reads it
    Given folders that I expanded in the last session, or that are around the open folder
    When chidori shows them expanded again
    Then none of them is read
    When I collapse one and expand it again
    Then only that one is read

  @ui
  Scenario: A slow folder doesn't hold me up
    Given I expanded a folder and the NAS doesn't answer
    Then its row says that it is loading
    And I can open other folders, expand them, or collapse this one
    When I collapse it and expand it again
    Then it is still read only once

  @services
  Scenario Outline: A folder that can't be listed changes nothing
    Given a folder with known subfolders
    When I expand it and <problem>
    Then I'm told in plain words what went wrong
    And everything in the catalog stays as it was
    When the problem is solved and I expand the folder again
    Then I see its subfolders

    Examples:
      | problem                            |
      | the volume isn't mounted           |
      | the volume disconnects             |
      | the NAS doesn't answer in time     |
      | I have no permission for it        |
      | the folder is no longer there      |

  @services
  Scenario Outline: Expanding a folder never disturbs other work
    Given <work> is running
    When I expand a folder
    Then I see its subfolders before that work is done
    And the work carries on and ends as it would have

    Examples:
      | work                 |
      | indexing             |
      | checking for changes |

  @services
  Scenario: Indexing takes over what I found
    Given indexing is running
    When I expand a folder that it hasn't reached yet
    Then the subfolders I see are indexed too

  @services
  Scenario: Folders deleted during indexing are left to it
    Given indexing is running and a subfolder is deleted on the NAS
    When I expand the folder above it
    Then the subfolder isn't marked as missing by that
    When I expand it again after indexing
    Then it is

  @ui
  Scenario: Looking for deleted folders doesn't hold me up
    Given a folder whose subfolders I have seen, one of which is deleted on the NAS
    When I expand the folder again
    Then its row stops saying that it is loading as soon as I see its subfolders
    And the deleted one goes away a moment later

  @services
  Scenario: A folder that was found to be deleted doesn't come back
    Given I expand a folder while the NAS is slow
    When a subfolder is deleted and indexing notices it before I see the result
    Then the subfolder stays missing

  @persistence
  Scenario: New folders inside a chosen folder are chosen too
    Given a folder I chose to index
    When expanding it finds a new subfolder
    Then the subfolder is chosen too
    And it waits until chidori next looks for new folders to index

  @services
  Scenario: Choosing folders works while another one is being listed
    Given I choose to index a folder
    When expanding it finds a new subfolder at the same moment
    Then the folder and the new subfolder are indexed

  @ui
  Scenario: A folder with many photos can be expanded
    Given a folder with 10,000 photos and one subfolder
    When I expand it
    Then I see only the subfolder, and no photo is in the catalog
