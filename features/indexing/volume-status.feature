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
  Scenario Outline: chidori notices by itself that the volume is gone or back
    Given the library is open and I do nothing
    When the volume is unmounted
    Then I see that it is unavailable, and what I can do
    When it is mounted again <where>
    Then I see the library as before, with the same folder open
    And VoiceOver says once that the volume is gone, and once that it is back

    Examples:
      | where              |
      | in the same place  |
      | under another path |

  @ui
  Scenario: An interrupted job can go on once the volume is back
    Given the volume disconnected while indexing and was unmounted
    Then chidori doesn't offer to resume indexing
    When the volume is mounted again and I do nothing
    Then chidori offers to resume indexing
    And I still see that the volume disconnected while indexing

  @ui
  Scenario: Another volume changes nothing
    Given the library is open
    When I connect another drive, or a share that isn't the library's
    Then the volume is shown as before
    And the library isn't read again

  @ui
  Scenario: The volume changes while the library refreshes
    Given a refresh of the library looked for the volume while it was gone
    When the volume is mounted again before that refresh ends
    Then the volume is shown as available

  @ui
  Scenario: The NAS answers only long after chidori was opened
    Given chidori was just opened and the NAS doesn't answer
    And the volume is shown as unavailable
    When the NAS answers and I do nothing
    Then the volume is shown as available

  @ui
  Scenario Outline: macOS hasn't reported yet that the volume is gone
    Given the volume is gone, but macOS hasn't reported it
    When chidori finds that out while I <action>
    Then I see that the volume is unavailable

    Examples:
      | action                        |
      | expand a folder               |
      | look at a photo in Loupe view |

  @services
  Scenario: A lookup from before the change doesn't count
    Given looking up the volume takes long and began before the volume was unmounted
    When macOS reports the change
    Then chidori looks again after that lookup
    And the volume is shown as unavailable

  @services
  Scenario: chidori waits for the NAS after a change
    Given macOS reported a change
    And looking up the volume takes longer than a refresh waits
    Then chidori goes on waiting for the answer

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

  @ui
  Scenario Outline: VoiceOver says once why something failed without the NAS
    Given chidori hasn't noticed yet that the volume is gone
    When I <try>
    Then VoiceOver says only once that the volume is missing, and what I can do

    Examples:
      | try                    |
      | index everything       |
      | open an indexed folder |

  @ui
  Scenario: The NAS is gone or back only for a moment
    When the volume changes again before VoiceOver has said how it is
    Then VoiceOver says only how it is now

  @ui
  Scenario: VoiceOver doesn't repeat how the NAS is
    Given VoiceOver said that the volume is gone
    When chidori can't read its catalog, and the next time it can
    Then VoiceOver says nothing about the volume, unless it is back
    When I choose Check Volume Again, and chidori reads the library anew before that check ends
    Then VoiceOver says nothing about the check
