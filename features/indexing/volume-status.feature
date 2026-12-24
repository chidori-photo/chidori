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

  @services
  Scenario Outline: A NAS that doesn't answer doesn't hold up the app
    Given <earlier>
    And looking up the volume is blocked now
    When the library refreshes
    Then the volume is shown as <status> after a short wait
    And once the lookup has ended, however late, the library shows its answer when it refreshes

    Examples:
      | earlier                               | status      |
      | the volume was available a moment ago | available   |
      | chidori was just opened               | unavailable |

  @services
  Scenario: A slow NAS isn't shown as unavailable
    Given chidori was just opened
    And looking up the volume takes a few seconds
    When the library refreshes several times
    Then all refreshes wait for the same lookup
    And the volume is shown as available

  @ui
  Scenario: VoiceOver says that the NAS is gone or back
    Given the library is open
    When chidori notices that the volume is gone
    Then VoiceOver says so once, and what I can do
    When I choose Check Volume Again and it is still gone
    Then VoiceOver says that once more
    When the volume is back and chidori notices it
    Then VoiceOver says so once
    And it says nothing while the volume stays as it is
