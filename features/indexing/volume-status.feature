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
      | earlier                               | status        |
      | the volume was available a moment ago | available     |
      | chidori was just opened               | not answering |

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
    And the volume is shown as not answering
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

  @ui
  Scenario: I connect the volume
    Given the volume isn't mounted
    When I choose Connect
    Then macOS connects the share that my library is on
    And I see my library as before, with the same folder open

  @ui
  Scenario Outline: The volume goes away and comes back while the window is open
    Given the window shows a library that is <indexed>
    When the volume is unmounted and I do nothing
    Then Connect is in the message, the toolbar and the Library menu
    When the volume is mounted again and I do nothing
    Then Connect is gone from the message and the toolbar, and gray in the Library menu

    Examples:
      | indexed            |
      | not indexed yet    |
      | completely indexed |

  @ui
  Scenario: Connecting ends while the NAS doesn't answer
    Given macOS answered that the share is connected
    When the NAS doesn't answer chidori's look for the volume
    Then I don't read that chidori is connecting
    And I can choose Connect again

  @ui
  Scenario: macOS answers after chidori couldn't read its catalog
    Given chidori is connecting
    And chidori couldn't read its catalog since
    When macOS answers with an error
    Then I see no error from connecting

  @ui
  Scenario: While chidori connects
    Given the volume isn't mounted
    When I choose Connect and macOS hasn't answered yet
    Then I read that chidori is connecting
    And I can't choose Connect again

  @ui
  Scenario Outline: Connecting doesn't work
    Given the volume isn't mounted
    When I choose Connect and <end>
    Then I read <what>
    And I can choose Connect again

    Examples:
      | end                                            | what                              |
      | the server doesn't answer                      | that it didn't answer             |
      | the server can't be reached                    | that it can't be reached          |
      | the server doesn't accept the user or password | that they weren't accepted        |
      | the server has no such share                   | that there is no such share       |
      | macOS answers with another error               | the error number                  |
      | macOS connects a share without my library      | that chidori can't find it there  |

  @ui
  Scenario: I cancel macOS's dialog
    Given the volume isn't mounted
    When I choose Connect and cancel macOS's dialog
    Then I read that the volume is unavailable, and no error
    And I can choose Connect again

  @ui
  Scenario: macOS answers after the volume is back
    Given chidori is connecting
    And the volume came back by itself
    When macOS answers with an error
    Then I see no error, also not when the volume goes away again

  @ui
  Scenario: macOS answers after I opened another folder
    Given chidori is connecting
    When I open another folder, and then macOS connects the share
    Then that folder stays open

  @ui
  Scenario: The library is on a drive of this Mac
    Given the library's volume is a local drive and isn't mounted
    Then I don't see Connect
    And I read to connect the drive
    And I can choose Check Volume Again

  @services
  Scenario: A server that never answers
    Given macOS never answers a request to connect
    Then chidori gives the request up after a time limit
    And I can choose Connect again
