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
