Feature: Keywords
  I give photos and videos words such as "Rome" to find them again. A keyword can
  be nested in another, such as Rome in Italy. Keywords exist only in the
  catalog, stay with the photo they were given to, and are never lost.

  @domain
  Scenario Outline: A name is kept as I typed it, without superfluous spaces
    When I type <typed> as the name of a keyword
    Then the keyword is called <name>

    Examples:
      | typed                                         | name        |
      | "New", spaces, a tab, a line break and "York" | New York    |
      | "black\|white / grey"                         | the same    |
      | "Café" with the accent as its own character   | Café in NFC |

  @domain
  Scenario Outline: What can't be a name
    When a name <has>
    Then it is refused with that reason

    Examples:
      | has                    |
      | , or ;                 |
      | < or >                 |
      | nothing visible        |

  @domain @persistence
  Scenario: Text from the web doesn't make a second keyword that looks the same
    Given the keyword Rome
    When I paste "Rome" with a zero-width space or another invisible character in it
    Then I get the keyword that I already have
    But emoji and scripts that need such characters keep them
    And an emoji is the same keyword in color and in black

  @domain
  Scenario Outline: I type several and nested keywords at once
    When I type <typed>
    Then that means <keywords>

    Examples:
      | typed                | keywords                           |
      | Italy > Rome, Family | Rome inside Italy, and Family      |
      | , Rome,, ;Family;    | Rome and Family                    |
      | Italy >              | nothing, because a name is missing |

  @domain @services
  Scenario Outline: A typed name means the keyword that I already have
    Given the keywords Food in Italy, Food in France, and Rome in Italy
    When I type <typed>
    Then <result>

    Examples:
      | typed        | result                                     |
      | rome         | I get Rome in Italy                        |
      | Italy > Food | I get Food in Italy                        |
      | Food         | I have to pick one of the two              |
      | Spain        | there is a new keyword Spain at the top    |
      | Italy > Pisa | there is a new keyword Pisa inside Italy   |

  @domain
  Scenario Outline: A path whose name already exists elsewhere
    Given the keywords Kyoto in Japan, Food in Italy, Food in France, and Asia
    When I type <typed>
    Then <result>

    Examples:
      | typed                      | result                                                                    |
      | Travel > Japan             | I am asked whether to move Japan into Travel or to create a second one    |
      | Asia > Food                | I am asked whether to move one of the two, or to create another one       |
      | Kyoto > Japan              | I can only create a second one, because Kyoto is inside Japan             |
      | Travel > Japan > Kyoto     | I am asked about Japan, and about Kyoto only if I want a second Japan     |
      | Travel > Japan, Travel > Kyoto | I am asked about both at once                                         |
      | Travel > Japan, Japan      | I am asked about the second part only if I want a second Japan            |
      | Travel > Japan, Asia > Japan | I can move Japan only once, and else create a second one                |
      | Italy > Pizza, France > Pizza | there are two new keywords, and I am asked nothing                     |
      | Japan                      | I get the one that exists                                                 |

  @domain @services
  Scenario: Random texts do what their questions said
    When I type any texts and answer whatever I am asked
    Then the photo has one keyword for each part, and keeps the others
    And only the keywords that I wanted to move are in another place
    And there is no second keyword with a name that I wasn't asked about
    And one undo takes all of it back

  @domain @services
  Scenario: A name that I typed twice is one keyword
    Given no keywords
    When I type "Italy > Rome, Rome"
    Then there is one Rome, inside Italy
    And the photo has it once

  @domain @services
  Scenario: I pick for all names that exist in several places at once
    Given the keywords Food in Italy and Food in France
    When I type "Family, Food > Pizza, Food"
    Then Family is a new keyword
    And I have to pick one of the two for "Food > Pizza" and for "Food"
    And nothing changes until I did
    But in "Food > Pizza, Pizza", both mean the same Pizza once I picked the Food

  @domain
  Scenario: Suggestions ignore case and accents
    Given the keywords Café and Decaf
    When I type "CAF"
    Then I am offered Café and then Decaf
    But "Cafe" and "Café" are two keywords

  @domain
  Scenario: Keywords form a tree
    Then two keywords under the same parent never have the same name, whatever its case
    And no keyword is ever inside itself

  @services
  Scenario: Giving keywords to several photos
    When I give two photos "Italy > Rome, Family"
    Then both have Rome and Family
    And neither has Italy as a keyword of its own
    And I can see how many of the selected photos have each keyword

  @services
  Scenario: Only what really changed is remembered
    Given two photos, one of which has the keyword Rome
    When I give Rome to both
    Then only the other one counts as changed, with its size and modification time
    When I take Rome away from both and from a third one
    Then only the first two count as changed

  @services
  Scenario Outline: One of the photos isn't the one that I saw
    Given two photos that the window shows
    When one of them <changed>
    And I add or remove a keyword for both
    Then neither changes
    And no new keyword is left over

    Examples:
      | changed                                 |
      | has another size or time                |
      | was moved or renamed                    |
      | is gone from the catalog                |

  @services
  Scenario: A missing photo can get keywords
    Given a photo whose file is missing
    When I add or remove a keyword
    Then it has the change

  @domain @services
  Scenario: Files that chidori can't show get no keywords
    Given a photo, a video and an unsupported file
    When I give all three a keyword
    Then the photo and the video have it, and the unsupported file doesn't
    And I can see how many files were left out
    But I can give all three a color label

  @services
  Scenario: Only files that chidori can't show
    Given an unsupported file, and the keyword Rome in Italy
    When I give the file a new keyword, for which Rome would be moved
    Then it is refused
    And Rome is still in Italy, and there is no new keyword
    And there is nothing to undo

  @services
  Scenario: What counts is what the file is when the keyword is saved
    Given a photo that the window shows
    When chidori can't decode it by the time I give it a keyword
    Then the keyword is refused
    But a file that the window shows as unsupported gets it if it is a photo by then

  @services
  Scenario: A photo that can't be decoded for a while keeps its keywords
    Given a photo with the keyword Rome
    When it becomes an unsupported file
    Then it still has Rome
    And I can remove Rome, undo that, redo it and undo it again
    When it is a photo again
    Then it has Rome

  @services
  Scenario: The keywords of an unsupported file follow it
    Given an unsupported file with a keyword from when it was a photo
    When it is moved
    Then it has the keyword in its new place

  @services
  Scenario Outline: Keywords follow their photo
    Given a fingerprinted photo with the keyword Rome and no color label
    When <what happens>
    And everything was checked again
    Then <afterwards>

    Examples:
      | what happens                                                | afterwards                                                        |
      | it is moved or renamed                                      | it has Rome in its new place                                      |
      | its folder is renamed                                       | it has Rome there                                                 |
      | it is moved, and gets Family before chidori recognizes it   | it has Rome and Family                                            |
      | it is moved, and both items have different color labels      | both items keep their own label and keywords                      |
      | it is copied                                                | it keeps Rome, and the copy has no keyword                        |
      | another photo replaces it under the same name               | it is missing and has Rome, and the new photo has none            |
      | its file or folder is gone                                  | it is missing and has Rome                                        |
      | only its time changes                                       | it is the same item and has Rome                                  |
      | it is replaced and then put back                            | it has Rome again                                                 |
      | it is gone and is found elsewhere later                     | it has Rome there                                                 |
      | it is moved, and there is a second copy                     | it is missing and has Rome, and the copies have none              |

  @services
  Scenario: The photo that was there meanwhile keeps its own keywords
    Given a photo with the keyword Rome that another photo replaced
    And I gave Family to the other one
    When the first photo is put back
    Then it has Rome
    And the other one is missing and has Family

  @services
  Scenario: Refilling an inbox passes no keyword on
    Given a photo with the keyword Rome in my inbox
    When three more photos take its name, one after another
    Then none of them has Rome
    When the first photo is found in another folder
    Then it has Rome there

  @services
  Scenario: Without a fingerprint, keywords stay with the missing photo
    Given a photo with the keyword Rome that has no fingerprint yet
    When it is moved
    Then the missing photo has Rome
    And the photo in the new place has none

  @services
  Scenario: I give a keyword to a photo that was just replaced
    Given a photo that I see, whose file was replaced a moment ago
    When I give it Rome while chidori reads the folder
    Then the missing photo has Rome
    And the new photo doesn't have it

  @persistence
  Scenario: Keywords survive reopening the catalog
    Given photos with nested keywords
    When I open the catalog again
    Then every photo has its keywords, and they are nested as before

  @persistence
  Scenario: The catalog itself refuses to lose or damage keywords
    Then it refuses to delete a photo or a keyword that is still linked
    And it refuses a second keyword with the same name under the same parent
    And it refuses to put a keyword inside itself
    And a match that forgot to hand over the keywords fails as a whole

  @persistence
  Scenario: The keywords of a large selection are found at once
    Given 10,000 selected photos
    When I look at their keywords or add one
    Then only the links of these photos are read, through an index
