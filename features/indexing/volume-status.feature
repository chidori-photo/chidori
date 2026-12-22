Feature: Volume status
  chidori reports whether the root volume currently resolves to an absolute
  mount path.

  @services
  Scenario: Reporting an available root volume
    Given a catalog with a root folder on a tracked volume
    And the mount resolver returns an absolute path for that volume
    When I query volume status
    Then it is available with the stored volume ID and normalized identity
    And the resolver was asked about the stored volume ID

  @services
  Scenario: Reporting an unavailable root volume
    Given a catalog with a root folder on a tracked volume
    And the mount resolver returns no path, an empty path, a whitespace-only path or a relative path
    When I query volume status
    Then it is unavailable with the stored volume ID and normalized identity

  @services
  Scenario: Volume status requires a root and a stored volume
    Given a catalog without a root folder
    When I query volume status
    Then it fails as root folder not found

  @services
  Scenario: Missing stored volume row fails volume status
    Given a root whose stored volume row is missing
    When I query volume status
    Then it fails as invalid stored data
