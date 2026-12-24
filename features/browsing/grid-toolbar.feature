Feature: The toolbar below the photos
  The toolbar over the lower edge of the grid says how I see the photos and lets me
  change it. subfolders.feature describes the switch at its left end.

  Rule: In random order, I choose and repeat the shuffle in the toolbar

    @ui
    Scenario: The shuffle in use
      Given the photos are in random order
      When I look right of the sort menu
      Then I see a menu named after the preset in use, or Custom if none has these settings
      And next to it a button that reshuffles the photos
      But when the photos are sorted in another way, neither is there

    @ui
    Scenario: Choosing a preset
      When I open the shuffle menu
      Then I see all presets, also those that I saved, and Shuffle Settings…
      And the one in use has a check mark
      When I choose another one
      Then the photos are shuffled that way at once

    @ui
    Scenario: Reshuffling with one click
      When I press the button next to the shuffle menu
      Then I see the photos in another random order

    @ui
    Scenario: The sort menu is short
      When I open the sort menu in the toolbar
      Then it has only the four sort orders
      But the View menu still has the presets, the shuffle settings and Reshuffle too

    @ui
    Scenario: While the photos of one folder are being sorted
      Given chidori is reading the photos of the open folder in another sort order, without those in subfolders
      Then I can't use the switch, the sort menu, the shuffle menu or Reshuffle
      And the same items of the View menu are off

    @ui
    Scenario: With the keyboard
      Given Keyboard Navigation is on in the settings of macOS
      When I press Tab again and again
      Then I get to the switch, the sort menu, the shuffle menu, Reshuffle, the color label and the thumbnail size, in this order
      And I see a frame around the control that has it, also around Reshuffle

    @ui
    Scenario: With VoiceOver and the mouse
      Then VoiceOver says the name of each control, and which order and preset are in use
      And each control has a tooltip, which also says what the toolbar has no room for

  Rule: Everything fits, and nothing jumps

    @ui
    Scenario Outline: Whatever I do, the label and the thumbnail size stay where they are
      Given a window of any width
      When <I do something>
      Then the color label and the thumbnail size are in the same place as before
      And no control covers another one or ends outside the toolbar

      Examples:
        | I do something                          |
        | I change the sort order                 |
        | I choose a preset with a very long name |
        | I select one photo, or thousands        |
        | I open Loupe view                       |

    @ui
    Scenario: Less room
      Given the photos are in random order, in a wide window
      When I make the window narrower, or show the right panel
      Then first the word "Sort:" goes, and then the name of the preset, which leaves its symbol
      And in the smallest window, between the widest sidebar and the right panel, a color label is only its name, without the word "label"
      But without a color it is still "No label"
      And VoiceOver still says all of it
