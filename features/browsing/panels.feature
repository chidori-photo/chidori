Feature: Hide the panels around the photos
  I show and hide the filmstrip and the sidebar with the keys of Lightroom Classic, so
  that the photos get their place.

  Rule: One key hides a panel and shows it again

    @ui
    Scenario Outline: A key for each panel
      Given the grid or a large photo is shown
      When I press <key>
      Then the <panel> is gone and the photos take its place
      And the View menu offers to show it, with the same key
      When I press <key> again
      Then the <panel> is back

      Examples:
        | key | panel     |
        | F6  | filmstrip |
        | F7  | sidebar   |

    @ui
    Scenario: chidori remembers whether I want the filmstrip
      Given I hid the filmstrip
      When I open chidori again
      Then the filmstrip is still hidden

    @ui
    Scenario: Keys while I type
      Given I'm typing a name
      When I press F6 or F7
      Then no panel changes

    @ui
    Scenario: Keys in another window
      Given the settings or a sheet of the window have the keyboard
      When I press F6 or F7
      Then the panels stay as they are

  Rule: Hiding a panel changes nothing else

    @ui
    Scenario: I stay where I was
      Given I selected photos and scrolled the grid and the filmstrip
      When I hide the filmstrip and show it again
      Then the same photos are selected
      And the grid and the filmstrip show the same photos in the same place
      And the filmstrip is as tall as before

    @ui
    Scenario: Another photo while the filmstrip is hidden
      Given I hid the filmstrip
      When I go to a photo far away and show the filmstrip again
      Then the filmstrip shows that photo

    @ui
    Scenario Outline: The keyboard stays with the photos
      Given the <panel> has the keyboard
      When I hide it
      Then the keys act on the grid or the large photo

      Examples:
        | panel     |
        | filmstrip |
        | sidebar   |
