Feature: See how many photos a smart collection has
  Each smart collection in the sidebar says how many photos and videos fit it, so that I see
  where there is something to do without opening it. Counting happens in the background and
  never holds me up.

  Rule: The number is what the smart collection has

    @services
    Scenario Outline: What counts
      Given a smart collection whose rules find <photos>
      When I look at the sidebar
      Then its row has <number>

      Examples:
        | photos                                    | number    |
        | 3 photos and a video                      | 4         |
        | 3 photos, one of which is missing         | 2         |
        | 3 photos and an unsupported file          | 3         |
        | nothing                                   | 0         |
        | something, but a keyword of theirs is gone | no number |

    @ui
    Scenario: What isn't known has no number
      Given I just opened chidori
      Then a smart collection has no number until it is counted, and never 0 instead
      And a collection folder has none

    @ui
    Scenario: The number is easy to read
      Given a smart collection with 348,141 photos, one with a long name, and one in a collection folder
      When I look at their rows
      Then the numbers look like those of the folders and end in one line
      And the long name is cut off, and the tooltip has all of it and says "348,141 photos and videos"

  Rule: Counting never holds me up

    @ui
    Scenario: One after the other
      Given many smart collections without a number
      Then only one is counted at a time
      And first the open one, then those that I see in the list, and then all others

    @ui
    Scenario Outline: Something else goes first
      Given chidori is counting a smart collection
      When <what> begins
      Then that count ends at once, and the numbers that are there stay
      And afterwards chidori goes on with the others first, and then with that one

      Examples:
        | what                                          |
        | opening a folder or another smart collection  |
        | indexing                                      |

    @ui
    Scenario: I label one photo after the other
      Given chidori is counting smart collections
      When I give a photo a label, a rating or a keyword every few seconds, for minutes
      Then no count ends because of that, and all smart collections get their numbers
      And one that was being counted during a change is counted again after the others
      And soon after my last change, all numbers are right and nothing is counted anymore

    @ui
    Scenario: Nobody can see the numbers
      When I hide the list or the sidebar, or close the window
      Then nothing is counted until they are back

  Rule: A number stays until it may be wrong

    @domain @services @ui
    Scenario Outline: Only what a change can matter to is counted again
      Given smart collections with numbers
      When <change>
      Then only <collections> are counted again, and those that use them
      And the old numbers stay until the new ones are there

      Examples:
        | change                                           | collections                                                                |
        | a photo without a label gets a red one           | those that ask for red or for no label                                     |
        | a photo with 2 stars gets 4                      | those that ask for 3 or for 4 stars or more                                |
        | a photo gets Rome, which is inside Italy         | those that ask for Rome, Italy, no keyword or the number of keywords       |
        | I create, move or delete a keyword               | those that name any keyword, and if photos lose it, those above            |
        | I save other rules                               | the one with these rules                                                   |
        | I undo one of these                              | the same ones                                                              |

    @ui
    Scenario: Indexing or a check finds something
      When a check finds new, moved or missing photos, or indexing ends
      Then all smart collections are counted again
      And if that happens again and again, chidori pauses ten times as long as counting all of them takes
      And what I change myself doesn't wait for that

    @ui
    Scenario: The catalog can't be read
      When counting a smart collection fails
      Then it has no number until it could be counted

  Rule: The open smart collection has the number of the photos that I see

    @ui
    Scenario: Labeling in it
      Given a smart collection for red photos is open, with 4 photos
      When I take the label from one of them
      Then it stays in view, and the number stays 4
      When I choose Update Photos
      Then the number is 3 at once
      And also if I open a folder instead, the number is 3 after a moment

    @ui
    Scenario: A photo in it is missing
      Given the open smart collection shows 4 photos
      When a check finds that one of them is missing
      Then the photo stays in view, and the number is 3
