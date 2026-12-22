Feature: Volume identity
  The catalog recognizes a volume across disconnects without relying on mount path,
  fsid, volume identifier or the account used to mount it.

  @domain
  Scenario: SMB volumes are identified by server and share
    Given an SMB server "NAS.LOCAL" with share "Photos"
    When its volume identity is built
    Then the canonical key is "nas.local/photos"
    And the mount path and username are not part of the key

  @domain
  Scenario: Case and Unicode spelling variants identify the same volume
    Given two SMB volume identities with the same server and share spelled with different case or Unicode normalization
    When their canonical keys are compared
    Then both keys are equal

  @domain
  Scenario: A local volume is identified by its UUID
    Given a non-network volume with a UUID
    When its volume identity is built
    Then it has the local kind and a normalized UUID key

  @domain
  Scenario: Invalid volume identities are rejected
    Given a network volume with an empty server, an empty share, a separator or NUL in a component
    Or a local volume with a malformed UUID
    When I build the identity
    Then construction fails

  @domain
  Scenario: The same volume matches across spelling variants
    Given a root folder on volume "nas.local/photos"
    When I look up volume "NAS.LOCAL/Photos"
    Then I find the same volume record
