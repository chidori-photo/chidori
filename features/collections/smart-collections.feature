Feature: Smart collections
  I save rules under a name, such as "Italy, but not in Already printed". Which
  photos are in the collection follows from the rules, and never has to be kept
  up to date by hand.

  Rule: The catalog keeps my smart collections

    @domain @services @persistence
    Scenario: Saving a smart collection
      Given rules about labels, rejected photos, keywords, capture dates, folders, kinds and other smart collections
      When I save them under a name
      Then the smart collection has that name and exactly these rules
      And renaming it changes none of its rules

    @domain
    Scenario: Rules that say nothing are refused
      When I save a group without any rule in it
      Then it is refused

    @services
    Scenario: Rules can only name what exists
      When I save a rule about a keyword, folder or smart collection that is gone
      Then it is refused, and nothing has changed

    @persistence
    Scenario: Updating chidori keeps my catalog
      Given a catalog of the release before, with labels, keywords and missing photos
      When I open it with this version
      Then everything is still there
      And I can save smart collections in it

    @persistence
    Scenario: Going back to a version that doesn't know a rule
      Given a newer version of chidori saved a smart collection with a new kind of rule
      When I open it with this version
      Then chidori says that it can't read its rules, and doesn't leave out the new one
      And all other smart collections still work

    @persistence
    Scenario: One smart collection has a name that chidori can't read
      Given something else changed the name of a smart collection in the catalog
      When I look at my smart collections
      Then all of them are there, and that one has no name
      And giving it a new name makes it work again

  Rule: If the catalog can't be changed, I read why

    @persistence @ui
    Scenario Outline: I see why a smart collection or a collection folder couldn't be saved
      Given <problem>
      When I save, change, duplicate, move, rename or delete a smart collection, or make, move,
        rename or delete a collection folder
      Then nothing has changed, and the message names <cause> and doesn't only tell me to try again
      And what I typed in the editor is still there, and I can save it once the cause is gone

      Examples:
        | problem                | cause                                         |
        | my Mac's disk is full  | that there isn't enough space on this Mac     |
        | the catalog is damaged | that the catalog is damaged                   |

    @persistence @ui
    Scenario: Damage that a smart collection or a collection folder finds is shown at once
      Given a part of the catalog is damaged since the last check
      When I make one of these changes
      Then chidori says at once that I should restore the newest backup before I go on
      But a fault that can pass, such as a locked file or a full disk, doesn't count as damage

  Rule: Collection folders keep my smart collections in order

    @domain @services @persistence
    Scenario: Folders inside each other
      Given a collection folder "Trips" with the collection folder "Europe" in it
      When I save the smart collection "Italy" in "Europe"
      Then "Italy" is in "Europe", which is in "Trips"
      And moving or renaming "Europe" takes everything in it along, and changes no rule

    @domain @services @persistence
    Scenario Outline: A name that is taken
      Given a collection folder with the <kind> "Café" in it
      When I save, rename or move another collection or folder so that it would be called "<name>" there
      Then it is refused, and nothing has changed
      And I read that the <kind> "Café" has the name

      Examples:
        | kind              | name  |
        | smart collection  | CAFÉ  |
        | collection folder | café  |

    @domain @services
    Scenario: A name that chidori can't read is still taken
      Given something else changed the name of the collection folder "Trips" in the catalog
      When I save, rename or move another collection or folder so that it would be called "Trips" there
      Then it is refused, and I read which folder has the name
      And giving that one a new name frees the old one

    @domain @services
    Scenario: The same name in another place
      Given the smart collection "Italy" in a collection folder
      When I save another "Italy" in another folder, and one at the top level
      Then all three are there

    @domain @services @persistence
    Scenario: A folder can't get into itself
      Given a collection folder "Trips" with "Europe" in it, and "Italy" in that one
      When I move "Trips" into itself, into "Europe" or into "Italy"
      Then it is refused, and nothing has changed

    @domain @services @persistence
    Scenario: Deleting a collection folder with everything in it
      Given a collection folder with other folders in it, and smart collections that use each other
      When I delete it, after I read how many folders and smart collections that deletes
      Then all of them are gone, and no photo is

    @domain @services
    Scenario: The folder changed while I was asked
      Given I read how much deleting a collection folder deletes
      When there is more or less in it by the time I agree
      Then nothing is deleted, and I read the new numbers

    @domain @services
    Scenario: A smart collection outside uses one inside
      Given "Italy" leaves out what is in "Already printed", which is in a collection folder
      When I delete that folder or the one around it
      Then it is refused, and I read that "Italy" uses something in it
      And nothing is deleted

    @domain @persistence
    Scenario: Updating a catalog that has equal names
      Given a catalog of the release before with the smart collections "Rome", "rome" and "Rome 2"
      When I open it with this version
      Then all are at the top level with their rules, and those that use each other still do
      And only the second one has a new name, "rome 3"

  Rule: No smart collection uses itself

    @domain @services @persistence
    Scenario Outline: A loop is refused
      Given a chain of <count> smart collections, each using the one before
      When I make the first one use the last one
      Then it is refused, and nothing has changed
      And I read which smart collections are on the way

      Examples:
        | count |
        | 1     |
        | 2     |
        | 4     |

    @domain @services
    Scenario: Two ways to the same smart collection
      Given two smart collections that both use "Already printed"
      When I save a third one that uses both
      Then it is saved

  Rule: Nothing that a rule names disappears unnoticed

    @services
    Scenario: Deleting a smart collection that others use
      Given "Italy" leaves out what is in "Already printed"
      When I delete "Already printed"
      Then it is refused, and I read that "Italy" uses it

    @services
    Scenario: Deleting a keyword that a rule names
      Given a smart collection with the keyword Rome
      When I delete Rome
      Then the keyword is deleted, and the rule still names it
      And undoing the deletion makes the smart collection work as before

  Rule: A smart collection has the photos that its rules describe

    @services
    Scenario: Each rule and its opposite
      Given photos, videos and other files with and without labels, ratings, keywords and capture dates
      When I open a smart collection with one rule, and one with "not" around the same rule
      Then every item is in exactly one of them
      And photos whose file is missing are in them like all others

    @services
    Scenario: Rejected photos
      Given a rejected photo, one with one star and an unrated one
      When I open a smart collection for rejected photos
      Then only the first one is in it
      And one for photos that aren't rejected has the other two

    @services
    Scenario: Photos with stars
      Given a rejected photo, an unrated one, and photos with one, three and five stars
      When I open a smart collection for photos with three stars or more
      Then those with three and five stars are in it
      And one for photos with one star or more has neither the rejected nor the unrated one

    @domain @services
    Scenario Outline: The number of keywords
      Given a photo without keywords, one with Rome, which is in Italy, and one with Rome and Family
      When I open a smart collection for photos whose number of keywords <condition>
      Then I see the photos with <found>
      And one with "not" around the same rule has all others

      Examples:
        | condition          | found                        |
        | is 0               | no keyword                   |
        | is 1               | Rome                         |
        | is less than 2     | no keyword; and Rome         |
        | is at most 1       | no keyword; and Rome         |
        | is at least 2      | Rome and Family              |
        | is more than 1     | Rome and Family              |
        | is between 1 and 2 | Rome; and Rome and Family    |

    @services
    Scenario: No keywords in two ways
      Given photos, videos and other files, some of them without keywords
      When I open a smart collection for items whose number of keywords is 0
      Then it has the same as one for items without any keyword

    @domain
    Scenario: A number that no photo can have
      When I save a rule with the number of keywords -1 or 10,000
      Then it is refused
      But "is between 5 and 2" is the same as "is between 2 and 5"

    @services
    Scenario Outline: A filter by rating as a smart collection
      Given I filter by <rating>
      When I open a smart collection with the rules of that filter
      Then it has the same photos

      Examples:
        | rating          |
        | 3 stars or more |
        | no rating       |
        | rejected        |
        | not rejected    |

    @domain @services
    Scenario Outline: Text in the path
      Given my root folder "Photos" with the photos "Winter/a.jpg", "Winterberg/b.jpg" and "Trips/winter/c.jpg"
      When I open a smart collection for photos whose path contains the path text <text>
      Then I see the photos <photos>
      And one with "not" around the same rule has all others

      Examples:
        | text     | photos              |
        | Winter   | a.jpg, b.jpg, c.jpg |
        | /Winter/ | a.jpg, c.jpg        |
        | /WINTER/ | a.jpg, c.jpg        |
        | r/c      | c.jpg               |
        | Photos   | none                |

    @domain @services
    Scenario: Accents and special characters in the path
      Given a folder "Café" and a photo "50%_a.jpg"
      When I look for path texts
      Then "CAFÉ" finds the folder, however its accent is stored, and "Cafe" doesn't
      And "%" and "_" find only names that have these characters

    @domain @persistence
    Scenario: A path text that says nothing is refused
      When I look for a path text that is empty or only has slashes
      Then it is refused, because it would find every photo

    @domain
    Scenario: Invisible characters that come along when pasting
      When I look for a pasted path text with a line break or a zero-width space
      Then it is refused, because I couldn't see why it finds nothing
      But one with an emoji that is made of several is allowed, because filenames have those

    @services
    Scenario: A smart collection that leaves out another one
      Given "Italy" has photos with the keyword Italy that aren't in "Already printed"
      When a photo of Italy comes into "Already printed"
      Then it is no longer in "Italy"

    @services @persistence
    Scenario: Something that a rule names is gone
      Given a smart collection for photos without the keyword Rome
      When I delete Rome and open the smart collection
      Then I read that its rules name a deleted keyword, and see no wrong photos
      And the same if I open another one that uses it

    @persistence
    Scenario: The order of my rules
      Given a smart collection with a slow rule before a fast one
      When I open it
      Then the fast rule is tested first
      And my rules stay in the order in which I put them

    @persistence
    Scenario: Many smart collections use the same one
      Given many smart collections that use each other in several ways, without a loop
      When I open the last one
      Then each of them is worked out only once

    @persistence
    Scenario: Too many smart collections in a row
      Given 12 smart collections, each using the one before twice
      When I open the last one
      Then I read that it uses too many others, and don't wait for minutes
      And all of them stay saved
