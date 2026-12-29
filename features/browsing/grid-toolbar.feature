Feature: The toolbar below the photos
  The toolbar over the lower edge of the grid says how I see the photos and lets me
  change it. subfolders.feature describes the switch at its left end.

  Rule: I can read it over every photo

    @ui
    Scenario Outline: Photos beneath the toolbar
      Given I scrolled until <photos> photos are beneath the toolbar
      When I look at it in light or in dark mode, in the smallest window and in a large one
      Then text and symbols have a contrast of at least 4.5 to 1 at every place in it

      Examples:
        | photos   |
        | white    |
        | black    |
        | colorful |

    @ui
    Scenario: The toolbar is a bar
      When I look at the lower edge of the photos, with or without the filmstrip and the right panel
      Then the toolbar is as wide as they are, and they go on beneath it
      And no click on it reaches a photo, also not at its ends or between its controls

  Rule: In random order, I choose and repeat the shuffle in the toolbar

    @ui
    Scenario: The shuffle in use
      Given the photos are in random order
      When I look right of the sort menu
      Then I see a menu named after the strategy in use
      And next to it a button that reshuffles the photos
      But when the photos are sorted in another way, neither is there

    @ui
    Scenario: Choosing a strategy
      When I open the shuffle menu
      Then I see Uniform, Stratified, Weighted, Distributed and Hierarchical, in this order
      And the one in use has a check mark
      And below them are Balance by and Shuffle Settings…
      When I choose another strategy
      Then the photos are in one new order at once, and the seed stays
      And it has the grouping, the strength and the limit that I chose last

    @ui
    Scenario: What a strategy does
      When the pointer rests on a strategy in the menu
      Then its tooltip says in one line what it does, in the words of the shuffle settings

    @ui
    Scenario Outline: Choosing what is balanced
      Given the photos are shuffled with <strategy>
      When I open the shuffle menu
      Then Balance by is <state>

      Examples:
        | strategy     | state                                                |
        | Uniform      | gray, and its tooltip says that it has no groups     |
        | Stratified   | there, with a check mark at the grouping in use      |
        | Weighted     | there, with a check mark at the grouping in use      |
        | Distributed  | there, with a check mark at the grouping in use      |
        | Hierarchical | gray, and its tooltip says that it takes the folders |

    @ui
    Scenario: Another grouping
      Given the photos are shuffled with Weighted, balanced by folder
      When I choose Kind under Balance by
      Then the photos are weighted by kind at once, with the same strength and limit

    @ui
    Scenario: Choosing what is balanced while the photos are sorted
      Given the photos are sorted by filename, and I shuffled them with Stratified before
      When I choose Kind under Balance by in the View menu
      Then the photos are shuffled with Stratified, balanced by kind, at once

    @ui
    Scenario Outline: One choice right after another
      Given I chose <first> in the shuffle menu, and its photos aren't there yet
      When I choose <second>
      Then the photos are shuffled with both

      Examples:
        | first                 | second                |
        | Weighted              | Kind under Balance by |
        | Kind under Balance by | Distributed           |

    @ui
    Scenario: Balance by while a strategy is still being shuffled
      Given the photos are shuffled with Uniform
      When I choose Weighted and open the shuffle menu before its photos are there
      Then Uniform still has the check mark, but I can use Balance by

    @ui
    Scenario: A strategy that also shows subfolders
      Given Show Photos in Subfolders is off, whatever the photos are sorted by
      When I open the shuffle menu, or Sort By in the View menu
      Then a line in it says that balancing folders turns on Show Photos in Subfolders
      And so does the tooltip of each strategy that would do it
      But I don't see the line with Uniform, which has nothing to balance
      And I see neither while they are shown already, or in a smart collection

    @ui
    Scenario: Reshuffling with one click
      When I press the button next to the shuffle menu
      Then I see the photos in another random order

    @ui
    Scenario: The sort menu is short
      When I open the sort menu in the toolbar
      Then it has only the five sort orders
      But the View menu also has the strategies, Balance by, the shuffle settings and Reshuffle

    @ui
    Scenario: Balancing from the View menu while photos are sorted
      Given the photos are sorted by filename, and I shuffled them with Weighted before
      When I point at one of the items of Balance by
      Then its tooltip says that it shuffles with Weighted

    @ui
    Scenario: While the photos of one folder are being sorted
      Given chidori is reading the photos of the open folder in another sort order, without those in subfolders
      Then I can't use the switch, the sort menu, the shuffle menu or Reshuffle
      And the same items of the View menu are off

    @ui
    Scenario: With the keyboard
      Given Keyboard Navigation is on in the settings of macOS
      When I press Tab again and again
      Then I get to the switch, the sort menu, the shuffle menu, Reshuffle, the rating, the color label and the thumbnail size, in this order
      And I see a frame around the control that has it, also around Reshuffle

    @ui
    Scenario: With VoiceOver and the mouse
      Then VoiceOver says the name of each control, which order and strategy are in use, and what the strategy balances
      And each control has a tooltip, which also says what the toolbar has no room for

  Rule: Everything fits, and nothing jumps

    @ui
    Scenario Outline: Whatever I do, the rating, the label and the thumbnail size stay where they are
      Given a window of any width
      When <I do something>
      Then the rating, the color label and the thumbnail size are in the same place as before
      And no control covers another one or ends outside the toolbar

      Examples:
        | I do something                          |
        | I change the sort order                 |
        | I choose another strategy               |
        | I select one photo, or thousands        |
        | I open Loupe view                       |

    @ui
    Scenario: Less room
      Given the photos are in random order, in a wide window
      When I make the window narrower, or show the right panel
      Then first the stars become one with their number, then the word "Sort:" goes, and then the name of the strategy, which leaves its symbol
      And in the smallest window with the right panel, "Random" is only the symbol for sorting
      And in the smallest window, between the widest sidebar and the right panel, a color label is only its name, without the word "label"
      But without a color it is still "No label"
      And VoiceOver still says all of it
