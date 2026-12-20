Feature: Add a root folder
  A catalog has one root folder, added in place on a volume. Adding a root
  folder remembers the volume and leaves folder indexing for a later explicit scope.

  @domain
  Scenario: Adding a root folder creates the volume and root folder in not-indexed state
    Given an empty catalog
    When I add the root folder "Library" on an SMB volume
    Then the catalog has one root folder named "Library"
    And the root folder is not indexed
    And the volume is remembered by its server and share

  @domain
  Scenario: Adding a second root folder is rejected
    Given a catalog with a root folder
    When I add another root folder
    Then it is rejected as already having a root folder
    And the existing root folder is unchanged

  @domain
  Scenario: The same volume matches across spelling variants
    Given a root folder on volume "nas.local/photos"
    When I look up volume "NAS.LOCAL/Photos"
    Then I find the same volume record
