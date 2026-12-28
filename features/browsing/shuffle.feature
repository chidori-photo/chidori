Feature: Shuffle strategies
  Photos can be shuffled in several ways. A plain shuffle treats all photos
  alike, so a folder, year or label with many photos fills most of the view.
  The other strategies balance groups of photos against each other. Every
  shuffle can be repeated exactly, and never hides or repeats a photo.

  Rule: Every strategy shows all photos in a repeatable order

    @domain
    Scenario: Every photo appears exactly once
      Given photos in groups of very different sizes
      When I shuffle them with any strategy
      Then I see every photo exactly once

    @domain
    Scenario: The same seed gives the same order
      Given photos I shuffled with a seed
      When I shuffle the same photos in the same way with that seed again
      Then I see them in the same order
      And it doesn't matter in which order the catalog lists the photos or groups

    @domain
    Scenario: Reshuffling gives another order
      Given photos I shuffled with a seed
      When I shuffle them with another seed
      Then I see them in another order

    @domain
    Scenario: Missing photos come last
      Given photos of which some are missing from the NAS
      When I shuffle them with any strategy
      Then the missing ones follow after all others, shuffled among themselves

    @domain
    Scenario: A plain shuffle has no favorites
      Given a few photos
      When I shuffle them many times without balancing
      Then every possible order comes up about equally often

  Rule: Photos can be balanced by what they have in common

    @domain
    Scenario: Photos are grouped by when they were taken
      Given a photo taken one minute before midnight on New Year's Eve
      And a photo taken one minute after midnight
      When I balance a shuffle by year, month or day
      Then they are in different groups

    @domain
    Scenario: Photos without a date or label are still shown
      Given photos of which some have no capture date
      When I balance a shuffle by year
      Then the photos without a date form a group of their own

    @domain
    Scenario: A photo with several matching groups is shown once
      Given a photo that belongs to several groups
      When I balance a shuffle by those groups
      Then the photo counts for one of them, chosen at random
      And no group is favored by its place in the list

  Rule: Stratified shuffle takes one photo of every group per round

    @domain
    Scenario: A small folder shows up as early as a huge one
      Given folders with 1,000, 100, 10 and 2 photos
      When I shuffle them stratified by folder
      Then each of the first 2 rounds has one photo from each of the 4 folders
      And each of the next 8 rounds has one photo from each of the 3 larger folders
      And the last 900 photos all come from the largest folder

    @domain
    Scenario: No group always goes first
      Given groups that all have photos left
      When I shuffle them stratified
      Then each round shows the groups in a new random order

  Rule: Weighted shuffle lets me choose how much to balance

    @domain
    Scenario Outline: The strength decides how much a large group dominates
      Given a folder with 900 photos and one with 100
      When I shuffle them many times, weighted with strength <strength>
      Then the first photo comes from the large folder in about <share> of the shuffles

      Examples:
        | strength | share |
        | 0        | 90%   |
        | 0.5      | 75%   |
        | 1        | 50%   |

  Rule: Distributed shuffle spreads each group over the whole order

    @domain
    Scenario: A small group doesn't come all at once
      Given a year with 10 photos among thousands from other years
      When I shuffle them distributed by year
      Then the 10 photos are spread from the start of the order to its end

  Rule: Hierarchical shuffle balances every level of the folder tree

    @domain
    Scenario: Folders alternate although one has more subfolders
      Given the folder Wildlife with many subfolders
      And the folder Landscapes with one subfolder
      When I shuffle them hierarchically
      Then photos from Wildlife and Landscapes take turns until one runs out
      And the subfolders of Wildlife take turns in the same way

    @domain
    Scenario: Photos next to subfolders take their turn
      Given a folder with photos of its own and two subfolders with photos
      When I shuffle it hierarchically
      Then its own photos count as one more subfolder
      And empty subfolders are skipped

    @domain
    Scenario: A damaged folder tree is reported
      Given folders that contain each other in a circle
      When I shuffle them hierarchically
      Then the shuffle fails with the reason instead of never ending

  Rule: The number of photos in a row from one group can be limited

    @domain
    Scenario Outline: The limit holds to the end whenever it can
      Given groups with <groups> photos
      When I shuffle them with a limit of <limit> in a row from one group
      Then I never see more than <limit> photos of one group in a row

      Examples:
        | groups        | limit |
        | 500 and 500   | 2     |
        | 600 and 400   | 2     |
        | 40, 30 and 20 | 1     |

    @domain
    Scenario: A limit that can't be held doesn't undo the balance
      Given folders with 1,000, 100, 10 and 2 photos
      When I shuffle them stratified by folder, with a limit of 2 in a row from one folder
      Then the first photos are as balanced as without the limit
      And the photos left of the largest folder follow in a row at the end

    @domain
    Scenario: A limit that can't be held still shortens long runs
      Given a folder with 800 photos and one with 200
      When I shuffle them weighted with strength 0 and a limit of 2 in a row from one folder
      Then the longest run from one folder is much shorter than without the limit

  Rule: An open shuffle stays calm while photos come and go

    @domain
    Scenario: New photos follow at the end
      Given a shuffled view
      When new photos arrive while it is open
      Then the photos already there keep their places
      And the new ones follow at the end, shuffled among themselves

    @domain
    Scenario: A photo that becomes missing keeps its place
      Given a shuffled view
      When the file of one of its photos goes missing while it is open
      Then the photo keeps its place

    @domain
    Scenario: Photos that are gone leave the others in order
      Given a shuffled view
      When some of its photos are gone
      Then the others stay in the same order

    @domain
    Scenario: A photo that comes back follows at the end
      Given a shuffled view that a photo has left
      When the photo comes back while the view is open
      Then it follows at the end like a new one

  Rule: A shuffle can show a folder alone or with everything below it

    @services
    Scenario: Photos of subfolders are shuffled in too
      Given a folder with photos of its own and photos in its subfolders
      When I shuffle the folder with its subfolders
      Then I see every photo in the folder and below it exactly once
      And no photo from a folder next to it, even if the names start the same
      But when I shuffle only the folder, I see just its own photos

    @services
    Scenario: Photos in a missing folder come last
      Given a folder with a subfolder that is missing from the NAS
      When I shuffle the folder with its subfolders
      Then the photos of the missing subfolder follow after all others

    @services
    Scenario: A photo that has just moved out isn't shown
      Given a shuffled folder
      When one of its photos is moved to another folder
      And I scroll to where the photo was
      Then I don't see the photo there

    @persistence
    Scenario: Shuffling a small folder doesn't read the whole library
      Given a library with millions of photos
      When I shuffle a folder with or without its subfolders
      Then only the photos of those folders are read, and nothing is sorted by the catalog

  Rule: One seed decides the random order of every folder

    @services
    Scenario: The same seed brings a shuffle back after a restart
      Given a folder I shuffled, and its seed
      When I quit chidori, open it again and shuffle the folder in the same way with that seed
      Then I see the same photos in the same order

    @services
    Scenario: Folders of the same size are shuffled differently
      Given two folders with the same number of photos
      When I shuffle both in the same way
      Then their photos are mixed in different ways
      And if the third photo by name comes first in one, that says nothing about the other

    @services
    Scenario: Reshuffling one folder changes the others too
      Given two folders I shuffled
      When I reshuffle one of them
      Then I see it in another order
      And the other folder has another order too when I open it
      And both stay that way when I open them again

    @services
    Scenario: Going back to a seed from before
      Given two folders I shuffled, and their seed
      When I reshuffle one of them and then enter that seed
      Then both folders have the order from before

    @services
    Scenario: Another strategy keeps the seed
      Given a folder I reshuffled
      When I choose another strategy or show the subfolders
      And then go back to how it was
      Then I see the order from before

  Rule: Photos stay in place while more are indexed

    @services
    Scenario: Watching a shuffled folder being indexed
      Given I opened an empty folder in random order
      When chidori indexes it and its subfolders
      Then new photos follow at the end, and those already there keep their places
      And once indexing ends, all photos are balanced as if I opened the folder now

    @domain @services
    Scenario Outline: Indexing that finds more photos
      Given a shuffled folder with 100 photos
      When chidori indexes it, finds <new> more and ends
      Then the 100 photos <what happens>

      Examples:
        | new | what happens                                     |
        | 1   | keep their places, and the new one is at the end |
        | 100 | keep their places, and the new ones follow       |
        | 101 | are shuffled again together with the new ones    |

    @domain @services
    Scenario: Several index jobs that each find some photos
      Given a shuffled folder
      When chidori indexes it again and again, or I pause and resume that, and each time some photos are new
      Then the photos that were there keep their places every time
      And also when all new photos together are more than those from the beginning

    @services
    Scenario: Indexing that finds nothing new moves nothing
      Given a shuffled folder
      When chidori indexes it again and finds no new photos
      Then the photos keep their places
      And those that are gone from the folder disappear

    @services
    Scenario: Photos found by a rescan stay at the end
      Given a shuffled folder where a rescan found a new photo, which followed at the end
      When chidori indexes the folder again and finds no new photos
      Then all photos keep their places

    @services
    Scenario: One photo leaves while another arrives
      Given a shuffled folder with its subfolders
      When a rescan finds that one photo moved out and another one moved in
      Then the first one disappears, and the other one follows at the end
      And a photo that moved from one subfolder to another keeps its place

  Rule: Only my latest choice counts

    @services
    Scenario: Reshuffling before the first order is there
      Given a large folder that chidori is still shuffling
      When I reshuffle it
      Then I see only the new order, whichever was finished first

    @services
    Scenario: Choosing another strategy during a reshuffle
      Given a large folder that chidori is still reshuffling
      When I choose another strategy
      Then I see the photos in the new way, with the new seed

    @services
    Scenario: Opening another folder during a reshuffle
      Given a large folder that chidori is still reshuffling
      When I open another folder in random order
      Then I see that one in a new order
      And the first folder has a new order too when I open it again

    @services
    Scenario: Sorting the photos during a reshuffle
      Given a shuffled folder that chidori is reshuffling
      When I choose another sort order
      Then the reshuffle is given up
      And every folder has the order from before when I shuffle it again

    @services
    Scenario: Photos arrive while a folder is being shuffled
      Given a large folder that chidori is still shuffling
      When new photos are indexed in the meantime
      Then the shuffle isn't started over
      And the new photos follow at the end once it is there

    @services
    Scenario: Changing my mind about a reshuffle
      Given a shuffled folder that chidori is reshuffling
      When I cancel that
      Then I still see the order from before
      And the other folders have theirs from before too
      And photos that arrived meanwhile follow at the end

    @services
    Scenario: Another view is open by the time a shuffle is there
      Given a folder that chidori is shuffling or checking for new photos
      When I choose another sort order or open another folder
      Then what was worked out for the first view doesn't show up there

    @services
    Scenario: A shuffle that fails
      Given a shuffled folder
      When another way to shuffle it, or a reshuffle, fails
      Then I still see the order from before
      And the other folders have theirs from before too
