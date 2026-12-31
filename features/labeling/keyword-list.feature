Feature: The Keyword List
  Below Keywording, the right panel has all keywords as a tree, as in Lightroom Classic.
  There I see which of them my photos have, and add and remove them.

  Rule: The list shows all keywords

    @ui
    Scenario: All keywords as a tree
      Given the keywords Family, and Rome in Italy
      When I show the right panel
      Then the Keyword List has Family and Italy, sorted as in Finder
      When I open Italy
      Then I see Rome below it, further to the right
      And closing Italy hides it again

    @ui
    Scenario: Opening a keyword above others
      When I open or close a keyword, again and again
      Then each row below it moves and still shows its box, its name and its number

    @ui
    Scenario: The section can be closed
      When I close the Keyword List
      Then it is still closed when I open chidori again, and Keywording isn't

    @ui
    Scenario: Finding a keyword by typing
      Given Italy is closed, and has Rome inside it
      When I type "ROM" in the field above the list
      Then I see only Italy with Rome inside it, without opening Italy
      When I empty the field
      Then I see all keywords again, and Italy is closed as before
      But if no keyword has the whole text in its name, I read that
      And this field has a magnifying glass, and the one for adding keywords has none

    @ui
    Scenario: Keywords that were added or are gone
      When I add a new keyword to a photo
      Then the list has it
      When I undo that
      Then the list doesn't have it anymore

    @ui
    Scenario: No keywords to show
      Then I read that there are none yet
      But if the catalog couldn't be read, I read that instead, and can try again

  Rule: A checkbox says which of my photos have a keyword

    @ui
    Scenario: The boxes of several photos
      Given three selected photos, all with Family and one with Rome
      Then the box of Family is checked, and that of Rome has a dash
      And the box of a keyword that none of them has is empty
      And VoiceOver reads each as a checkbox: the keyword with those it is in, on how many of the three it is, and checked, mixed or unchecked

    @ui
    Scenario: The boxes are clear
      Then checked, dash, dot and empty differ without color, in light and dark and with Increase Contrast
      And also in the highlighted row
      And the box has the same place in each row, and a long name makes no row higher

    @ui
    Scenario: Only a keyword inside another one is on my photos
      Given my photos have Alfama, which is in Lisbon, Portugal and Places
      Then the boxes of Lisbon, Portugal and Places have a dot, and are neither checked nor have a dash
      And it is the same whether they are open or closed, and while I narrow the list
      And its tooltip and VoiceOver say that a keyword inside it is on my photos
      And they say on how many, if that is certain
      When I click on the box of Portugal
      Then all of my photos have Portugal, and its box is checked
      And those of Places and Lisbon keep their dot

    @ui
    Scenario: The dot for what is inside follows my changes
      When I add a keyword inside Italy, remove it, undo that or select another photo
      Then the box of Italy has the dot only while a keyword inside it is on my photos

    @ui
    Scenario: Loupe view is about all selected photos too
      Given several selected photos
      When I open Loupe view, and go from one of them to the next
      Then the boxes are still about all of them

    @ui
    Scenario: Going to another photo
      When I select another photo
      Then its boxes take the place of the ones before in one step, without flickering
      But if reading its keywords takes longer than a tenth of a second, all boxes are off until then
      And until its keywords are read, a click on a box changes nothing

    @ui
    Scenario Outline: The boxes are off
      Given <reason>
      Then every box is there but off, paler than one that is empty, and its tooltip says why
      And VoiceOver says that the state isn't known

      Examples:
        | reason                                                  |
        | no photo is selected                                    |
        | the keywords of my photos couldn't be read              |
        | more photos are selected than can get a keyword at once |

  Rule: A click on the box adds or removes the keyword

    @ui
    Scenario: Adding and removing with the box
      Given three selected photos, one of them with Rome
      When I click on the box of Rome, which has a dash, or right beside it
      Then all three have Rome
      When I click on it again
      Then none of them has it

    @ui
    Scenario Outline: Something happens while I press on a box
      Given a selected photo without Rome
      When I press the mouse button on the empty box of Rome
      And <something happens> before I let go
      Then no photo changes, and I read that Rome wasn't added, and why
      And the box shows what the photos have that are selected now

      Examples:
        | something happens                              |
        | another photo is selected, or one more         |
        | I click another photo in Loupe view            |
        | the photo gets Rome in another way             |

    @ui
    Scenario: Changing my mind while I press on a box
      When I press the mouse button on a box, and let go beside it
      Then nothing changes
      But if I come back to the box before I let go, that is a click

    @ui
    Scenario: A box that is out of date
      Given some of my photos have Rome
      When I click on its box twice, before the list shows what the first click did
      Then all of them have Rome
      And a click right after undo doesn't take away what the undo gave back
      And while the boxes are off, neither a click nor Return changes anything

    @ui
    Scenario: In Loupe view all selected photos change
      Given several selected photos
      When I click on a box in Loupe view
      Then all of them change, and no other photo

    @ui
    Scenario: The same rules as for the field
      Then I am asked before I take a keyword away from many photos
      And if one of the photos isn't the one I selected, nothing changes, and I read why
      And I can undo each change
      And while I filter by the keyword, a photo that loses it stays until I choose Update Photos

    @ui
    Scenario: Nothing is selected
      When I press Return on a keyword
      Then I read that I have to select a photo first

    @ui
    Scenario: Photos and files that can't get keywords
      Given I selected two photos and an unsupported file
      When I click on the box of a keyword
      Then both photos have it, and the box is checked, because the other file doesn't count
      When I click on it again
      Then none of the three has it

    @ui
    Scenario: Only files that can't get keywords
      Given I selected only an unsupported file, which still has Rome
      Then the box of Rome is checked, and a click takes it away
      But every other box is off, also in the context menu, and says why

  Rule: The list stays where it is while I use it

    @ui
    Scenario: Ticking one keyword after the other
      Given I scrolled far down in the list
      When I click on the boxes of two neighbors, one after the other
      Then I hit both, because no row moves, not even for a moment
      And that is also so with Reduce Motion

    @ui
    Scenario: Going to photos with more or fewer keywords
      Given I scrolled far down in the list
      When I select a photo with many keywords, and then one with none
      Then each keyword of the list is where it was

    @ui
    Scenario: What I add appears above the list
      When I tick a keyword
      Then I see it in Keywording at once, without scrolling

    @ui
    Scenario: The list and the sections above it share the panel
      Given any of the sections above the list is open
      Then the list has the lower half of the panel until I move the line above it, and both halves scroll by themselves
      And also in the smallest window I see the field and the first keywords of each half
      And what the arrow keys choose is always in view
      But if only the list is open, it has all the room below the other headings
      And if only the list is closed, its heading is at the lower edge, and the others have the room

    @ui
    Scenario: Moving the line above the list
      When I drag the line, or choose More Room for Keyword List or More Room for Keywording in View > Panel Sizes
      Then it stays there after I hide the panel, close a section or open chidori again
      And each half keeps room for its headings, its field and three rows
      And neither a keyword more nor another photo ever moves it
      When I double-click it or choose Share Right Panel Equally
      Then both halves are equally high again

  Rule: The list changes what my photos have, not what I see

    @ui
    Scenario: Filtering the open folder by a keyword of the list
      Then nothing in the row of Italy filters by it with a click
      When I press Option-Return on Italy, or choose Show Only Photos with “Italy” in its context menu
      Then I see only the photos with Italy or a keyword inside it
      And it takes the place of the keywords that I filtered by before, but not of the labels
      When I press Option-Return on it again
      Then I see all photos

  Rule: A click on a name highlights the keyword

    @ui
    Scenario: Clicking on a name
      Given a selected photo, and the keyboard is with the photos
      When I click on the name of Rome, or on the empty space of its row
      Then Rome is highlighted, and VoiceOver reads it with the state of its box
      And the field above the list has the keyboard
      And no photo has changed, and the same photos are selected
      And Return, renaming, deleting and the arrow keys are about Rome
      When I press Escape
      Then the keyboard is back with the photos

    @ui
    Scenario: Clicking on a name while the list is narrowed
      Given I typed "rom" in the field above the list
      When I click on the name of Rome
      Then the text stays, and Return is about Rome
      And Escape empties the field first

    @ui
    Scenario: Closing the list while a keyword is highlighted
      Given Rome is highlighted
      When I close the Keyword List with its heading
      Then no keyword is highlighted, also once I open the list again

    @ui
    Scenario: Clicking twice
      When I double-click on a name
      Then the keyword is highlighted, and no photo changes
      And the list doesn't scroll, also far down in it
      And the box and the triangle do what they did before, and highlight nothing
      And a click on a box that is off does nothing

    @ui
    Scenario: Clicking beside the name that I am changing
      Given I am typing another name for Rome in its row
      When I click beside the field, or on what is wrong with the name
      Then the keyboard stays in the field with the name
      But a click on another name highlights that keyword

  Rule: I can read the names of deep keywords

    @ui
    Scenario: Many levels in a narrow panel
      Given keywords with long names, nine levels deep and all of them open
      Then each level is indented less than usual, so that I see a part of every name
      And I see the box and the number of every row in view
      But a list with up to four levels looks as before

    @ui
    Scenario: Scrolling sideways to the end of a name
      Given keywords with long names, nine levels deep and all of them open
      When I scroll the list sideways
      Then the names move, until I can read the longest one to its end
      And the boxes stay in view, and go no further than to the left edge
      And the numbers, the heading and the field above the list stay where they are
      And no row moves up or down
      And when I scroll down after that, the names stay scrolled sideways
      And a permanent scroll bar has its place below the last row, and moves none
      And with the pointer over that scroll bar, I can scroll up and down too

    @ui
    Scenario: Opening a keyword while the names are scrolled to their end
      Given I scrolled the list sideways to the end of the longest name
      And some numbers have got shorter since
      When I open, add or rename a keyword
      Then the names stay where they are
      But when the longest name goes away, the list ends with the longest one that is left

    @ui
    Scenario: Clicking while the names are scrolled sideways
      Given I scrolled the list down and sideways
      When I click on a box, or right beside it
      Then my photo gets the keyword in whose row I clicked, and no other
      When I click on what I see of a name
      Then the keyword of that row is highlighted, and no photo changes

    @ui
    Scenario: The start of the name that the keyboard is about
      Given I scrolled the list sideways
      When I go to a keyword with the arrow keys, or rename one
      Then I see its name from the start

  Rule: Everything works without the mouse

    @ui
    Scenario: Going through the list
      When I choose Go to Keyword List in the Keywords menu
      Then the panel and the section are there, and I can type in the field above the list
      When I press the down arrow
      Then the first keyword is highlighted, and VoiceOver reads it with the state of its box
      And the right arrow opens a keyword, and the left one closes it or goes to the one it is in
      And Return does what a click on the box does, and Option-Return filters by the keyword
      And holding one of them down does it only once
      And if Keyboard Navigation is on in System Settings, Space does what a click does to the box that has the keyboard
      And what is highlighted is always in view

    @ui
    Scenario: Going to the list again
      Given I typed "rom" in the field above the list, and went to Rome with the arrow keys
      When I press Shift-Command-K again
      Then I can still type in that field, and "rom" is still there
      And Rome is still highlighted and in view, and its name isn't being edited

    @ui
    Scenario: Leaving the list
      Given I typed something in the field above the list
      When I press Escape
      Then the field is empty, and I see all keywords
      When I press Escape again
      Then the keyboard is back with the photos

  Rule: It stays fast

    @ui
    Scenario: Thousands of keywords
      Given 2,000 keywords, all of them open
      Then only those in view are drawn
      And neither typing nor going to another photo reads all keywords from the catalog

    @ui
    Scenario: The smallest window
      Given the window is as small as it can get with the panel
      When the Keyword List is open
      Then I still see two columns of photos and a full row
