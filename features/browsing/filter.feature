Feature: Filter the open folder
  I narrow the photos in view down to those with certain keywords and color
  labels, with or without those in subfolders. A filter only hides photos: their
  order stays, and clearing the filter brings all of them back.

  Rule: A photo has to fit everything I choose

    @services
    Scenario Outline: Filtering by keyword
      Given Forum is nested in Rome, and Rome in Italy
      And three photos with one keyword each: Italy, Rome and Forum
      And a photo with Rome and Family
      When I filter by <keywords>
      Then I see <photos>

      Examples:
        | keywords         | photos                             |
        | Italy            | all four                           |
        | Rome             | all but the one with Italy         |
        | Forum            | only the one with Forum            |
        | Rome and Family  | only the one that has both         |
        | Italy and Forum  | only the one with Forum            |

    @domain @services
    Scenario Outline: Filtering by color label
      Given a red photo, a blue one and one without a label
      When I filter by <labels>
      Then I see <photos>

      Examples:
        | labels           | photos                             |
        | red              | the red one                        |
        | red and blue     | the red and the blue one           |
        | no label         | the one without a label            |
        | red and no label | the red one and the one without    |

    @services
    Scenario Outline: Filtering by rating
      Given a rejected photo, an unrated one, and photos with one, three and five stars
      When I filter by <rating>
      Then I see <photos>

      Examples:
        | rating          | photos                            |
        | 1 star or more  | the three with stars              |
        | 3 stars or more | those with three and five stars   |
        | 5 stars         | only the one with five            |
        | no rating       | only the unrated one              |
        | rejected        | only the rejected one             |
        | not rejected    | all but the rejected one          |

    @services
    Scenario: Rating, keywords and labels together
      Given a red photo with three stars, and a rejected red one with the keyword Rome
      When I filter by red and 1 star or more
      Then I see only the first one
      When I filter by Rome and rejected
      Then I see only the second one

    @services
    Scenario: Keywords and labels together
      Given photos with the keyword Rome, one of them red and one green
      When I filter by Italy, red and blue
      Then I see only the red one

    @services
    Scenario: No photo fits
      When I filter by a label that no photo has
      Then I see no photos

    @services
    Scenario: A keyword that was deleted meanwhile
      Given I filter by a keyword
      When it no longer exists
      Then I see no photos, because none has it

  Rule: The filter covers what the view shows

    @services
    Scenario: With and without subfolders
      Given photos with the keyword Rome in the open folder and in its subfolders
      When I filter by Rome
      Then I see those in subfolders only if the view includes them

    @services
    Scenario: Missing photos and other files
      Given a missing photo with the keyword Rome, and a file that is no photo
      When I filter by Rome
      Then I see the missing photo
      When I filter by "no label"
      Then I see the other file too

    @domain
    Scenario Outline: Some folders aren't indexed
      Given the open folder is indexed, but one of its subfolders is <state>
      When I look at the open folder with its subfolders
      Then chidori knows that photos may be lacking
      But not when I look at the open folder alone
      And a missing folder doesn't count

      Examples:
        | state                     |
        | not indexed               |
        | being indexed             |
        | out of date               |

  Rule: A filter never changes the order

    @domain @services
    Scenario: A random order stays and comes back
      Given a folder in random order
      When I filter it
      Then the photos I still see are in the same order as before
      When I clear the filter
      Then I see all photos in the order they had before

    @services
    Scenario: I change photos while I filter
      Given I filter by Rome
      When I remove Rome from a photo in view and give Forum to a hidden one, and update the photos
      Then the first is hidden and the other one is back in its place
      And all others keep their order

    @services
    Scenario: I change the filter before the last one was done
      Given a filter that is still looking for photos
      When I choose another one
      Then I never see the result of the first

  Rule: Filtering is quick

    @services
    Scenario: No filter costs nothing
      When I clear the filter
      Then the catalog isn't read

    @persistence
    Scenario: Only the photos in view are read
      Given a library with millions of photos
      When I filter a folder
      Then only its photos and their own keywords are read, through indexes
